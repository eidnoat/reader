// Vocabulary sync has no toggle any more.
//
// It used to be a switch on the cloud-sync screen of every native client. It is
// now always on: the core forces the flag when settings are saved and when they
// are read, so a configuration an older build wrote with the flag off cannot
// leave vocabulary sync silently disabled.

import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";

const REPO = path.join(import.meta.dirname, "..", "..");
const read = (rel) => fs.readFileSync(path.join(REPO, rel), "utf8");

test("no client offers a vocabulary sync switch", () => {
  for (const rel of [
    "android/app/src/main/java/com/eidnoat/reader/ui/cloudsync/CloudSyncScreen.kt",
    "apple/Shared/Settings/CloudSyncView.swift",
  ]) {
    const source = read(rel);
    assert.ok(!source.includes("syncVocabulary"), `${rel} still renders the toggle`);
    assert.ok(!source.includes("sync_vocabulary_label"), `${rel} still uses its label`);
  }
});

test("the core forces the flag on when settings are saved and loaded", () => {
  const core = read("crates/reader-core/src/lib.rs");
  const save = core.slice(core.indexOf("pub fn save_sync_settings"));
  const saveBody = save.slice(0, save.indexOf("\n    }"));
  assert.match(saveBody, /cfg\.sync_vocabulary = true;/, "save must normalise it");

  const load = core.slice(core.indexOf("pub fn load_sync_settings"));
  const loadBody = load.slice(0, load.indexOf("\n    }"));
  assert.match(loadBody, /cfg\.sync_vocabulary = true;/, "load must normalise it");
});

test("the label is gone from every string table", () => {
  for (const rel of [
    "apple/Shared/Resources/en.lproj/Localizable.strings",
    "apple/Shared/Resources/zh-Hans.lproj/Localizable.strings",
    "android/app/src/main/res/values/strings.xml",
    "android/app/src/main/res/values-zh/strings.xml",
  ]) {
    assert.ok(!read(rel).includes("sync_vocabulary_label"), `${rel} still defines it`);
  }
});
