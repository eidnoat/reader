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

test("per-item sync toggles are gone from the model and clients", () => {
  const model = read("crates/reader-model/src/sync.rs");
  for (const field of [
    "sync_progress",
    "sync_bookmarks",
    "sync_notes",
    "sync_shelf",
    "sync_vocabulary",
    "sync_books",
    "conflict_policy",
  ]) {
    assert.ok(!model.includes(field), `model still defines ${field}`);
  }

  const core = read("crates/reader-core/src/lib.rs");
  for (const field of [
    "cfg.sync_progress",
    "cfg.sync_bookmarks",
    "cfg.sync_notes",
    "cfg.sync_shelf",
    "cfg.sync_vocabulary",
    "cfg.sync_books",
    "cfg.conflict_policy",
  ]) {
    assert.ok(!core.includes(field), `core still mutates ${field}`);
  }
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
