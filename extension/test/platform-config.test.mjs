// Platform configuration that must not silently revert.
//
// This lives with the extension tests because it reads source files, not
// because it concerns the browser. The first case is a real regression: an
// Android reinstall restored the whole library from Auto Backup, so uninstall
// did not clear anything and a reader who expected a clean slate found their old
// books and words waiting.

import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";

const REPO = path.join(import.meta.dirname, "..", "..");
const ANDROID = path.join(REPO, "android/app/src/main");
const NS = "{http://schemas.android.com/apk/res/android}";

/** Reads android: attributes of <application> without a full XML parser. */
function applicationAttrs() {
  const xml = fs.readFileSync(path.join(ANDROID, "AndroidManifest.xml"), "utf8");
  const start = xml.indexOf("<application");
  const block = xml.slice(start, xml.indexOf(">", start));
  const attrs = {};
  for (const m of block.matchAll(/android:([\w]+)="([^"]*)"/g)) attrs[m[1]] = m[2];
  return attrs;
}

test("Android does not back up or transfer app data", () => {
  const attrs = applicationAttrs();
  assert.equal(attrs.allowBackup, "false", "uninstall must actually clear the library");
  // Belt and braces: some vendor images honour the extraction rules while
  // ignoring allowBackup, and this is the only copy of the reader's words.
  assert.equal(attrs.fullBackupContent, "false");
  assert.equal(attrs.dataExtractionRules, "@xml/data_extraction_rules");
});

test("the extraction rules exclude every domain, for both paths", () => {
  const file = path.join(ANDROID, "res/xml/data_extraction_rules.xml");
  assert.ok(fs.existsSync(file), "the manifest references this file");
  const xml = fs.readFileSync(file, "utf8");

  // Cloud backup covers Google Drive restores; device transfer covers a direct
  // phone-to-phone migration, which would otherwise carry the data across even
  // with cloud backup off.
  for (const section of ["cloud-backup", "device-transfer"]) {
    const block = xml.match(new RegExp(`<${section}>([\\s\\S]*?)</${section}>`));
    assert.ok(block, `${section} section is required`);
    for (const domain of ["root", "file", "database", "sharedpref", "external"]) {
      assert.match(
        block[1],
        new RegExp(`<exclude domain="${domain}" path="\\."\\s*/>`),
        `${section} must exclude ${domain}`,
      );
    }
  }
});

test("the reader's data really does live under filesDir", () => {
  // The exclusion above is only correct while this is true; if the data moved to
  // external storage the rules would no longer cover it.
  const app = fs.readFileSync(
    path.join(ANDROID, "java/com/eidnoat/reader/ReaderApp.kt"),
    "utf8",
  );
  assert.match(app, /filesDir\.resolve\("reader_data"\)/);
});
