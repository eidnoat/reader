/** Settings page: reads and writes the sync configuration via the worker. */

const FIELDS = ["endpoint", "region", "bucket", "rootPath", "accessKey", "secretKey"];

const statusEl = document.getElementById("status");
const lastSyncEl = document.getElementById("lastSync");
const enabledEl = document.getElementById("enabled");
const syncDetailsEl = document.getElementById("syncDetails");

/** Chrome rejects with DOMException too; String() hides its message. */
function describeError(error) {
  if (!error) return "unknown error";
  const name = error.name && error.name !== "Error" ? `${error.name}: ` : "";
  return error.message ? `${name}${error.message}` : String(error);
}

/**
 * Shows the credential fields only while sync is on.
 *
 * Leaving them visible when sync was off suggested they took effect on their
 * own; "Sync now" also only produced "Skipped (sync disabled)".
 */
function syncEnabledChanged() {
  const on = enabledEl.checked;
  syncDetailsEl.hidden = !on;
}

function setStatus(text, kind) {
  statusEl.textContent = text;
  statusEl.className = kind || "";
}

function send(type, payload = {}) {
  return chrome.runtime.sendMessage({ type, ...payload }).then((response) => {
    if (!response) throw new Error("no response from background");
    if (!response.ok) throw new Error(response.error || "background error");
    return response.result;
  });
}

function readForm() {
  const settings = {
    enabled: enabledEl.checked,
    endpoint: document.getElementById("endpoint").value.trim(),
    region: document.getElementById("region").value.trim() || "auto",
    bucket: document.getElementById("bucket").value.trim(),
    rootPath: document.getElementById("rootPath").value.trim() || "Reader",
    accessKey: document.getElementById("accessKey").value.trim(),
    secretKey: document.getElementById("secretKey").value,
  };
  return settings;
}

function fillForm(settings) {
  if (!settings) return;
  // A configuration saved before Save verified the bucket can carry
  // `enabled: true` with empty credentials. Show it as off so the switch never
  // claims a sync that cannot run.
  const complete = Boolean(
    settings.endpoint && settings.bucket && settings.accessKey && settings.secretKey,
  );
  enabledEl.checked = Boolean(settings.enabled) && complete;
  document.getElementById("endpoint").value = settings.endpoint || "";
  document.getElementById("region").value = settings.region || "auto";
  document.getElementById("bucket").value = settings.bucket || "";
  document.getElementById("rootPath").value = settings.rootPath || "Reader";
  document.getElementById("accessKey").value = settings.accessKey || "";
  document.getElementById("secretKey").value = settings.secretKey || "";
  syncEnabledChanged();
}

function describeLastSync(last) {
  if (!last) return "Never synced.";
  const when = new Date(last.at).toLocaleString();
  if (last.error) return `Failed at ${when}: ${last.error}`;
  if (last.skipped) return `Skipped at ${when} (${last.reason}).`;
  const books = last.books || [];
  const pulled = books.filter((b) => b.pulled).length;
  const pushed = books.filter((b) => b.pushed).length;
  const words = last.statuses ? last.statuses.total : 0;
  const failures = (last.failures || []).length;
  const base = `Last sync ${when}: ${books.length} site(s), ${pulled} updated locally, ${pushed} uploaded, ${words} word statuses.`;
  return failures ? `${base} ${failures} failure(s).` : base;
}

/**
 * Banner shown when the dictionary is unusable.
 *
 * "The query failed" and "the dictionary is empty" get different messages: the
 * first version collapsed both into the build instruction, so a broken worker
 * told the developer to re-run a script that had already run.
 */
async function refreshBanner() {
  const banner = document.getElementById("banner");
  banner.hidden = true;
  try {
    const status = await send("vocab:status");
    if (status.dictionaryReady) return;
    banner.innerHTML =
      "The offline dictionary is empty, so no word can be collected. " +
      "Run <code>./extension/scripts/build.sh</code> from the repository root, " +
      "then reload the extension.";
  } catch (error) {
    banner.innerHTML =
      "Could not reach the background worker, so the dictionary state is unknown. " +
      "Open <code>chrome://extensions</code> and check the service worker errors. " +
      `<br /><small>${describeError(error)}</small>`;
  }
  banner.hidden = false;
}

async function refresh() {
  const { last, settings } = await send("vocab:syncStatus");
  fillForm(settings);
  lastSyncEl.textContent = describeLastSync(last);
  await refreshBanner();
}

document.getElementById("save").addEventListener("click", async () => {
  const settings = readForm();
  if (settings.enabled && (!settings.endpoint || !settings.bucket || !settings.accessKey || !settings.secretKey)) {
    setStatus("Endpoint, bucket and credentials are required.", "err");
    return;
  }

  const button = document.getElementById("save");
  button.disabled = true;
  setStatus(settings.enabled ? "Checking the connection…" : "Saving…");

  try {
    const result = await send("vocab:saveSyncSettings", { settings });
    if (!result.saved) {
      // Nothing was stored, so the switch must not claim sync is on.
      enabledEl.checked = false;
      syncEnabledChanged();
      setStatus(`Not saved. ${result.error}`, "err");
      return;
    }
    setStatus(settings.enabled ? "Connected and saved." : "Saved.", "ok");
    await refresh();
  } catch (error) {
    enabledEl.checked = false;
    syncEnabledChanged();
    setStatus(`Not saved. ${describeError(error)}`, "err");
  } finally {
    button.disabled = false;
  }
});

// The switch drives which parts of the form are visible.
enabledEl.addEventListener("change", syncEnabledChanged);
syncEnabledChanged();

// ---- backup ----------------------------------------------------------------

const backupStatus = document.getElementById("backupStatus");

function setBackupStatus(text, kind) {
  backupStatus.textContent = text;
  backupStatus.className = kind || "hint";
}

document.getElementById("export").addEventListener("click", async () => {
  try {
    const payload = await send("vocab:export");
    const blob = new Blob([JSON.stringify(payload, null, 2)], { type: "application/json" });
    const url = URL.createObjectURL(blob);
    const stamp = new Date().toISOString().slice(0, 10);
    const link = document.createElement("a");
    link.href = url;
    link.download = `reader-vocabulary-${stamp}.json`;
    link.click();
    URL.revokeObjectURL(url);
    const count = (payload.entries || []).length;
    setBackupStatus(`Exported ${count} source(s).`, "ok");
  } catch (error) {
    setBackupStatus(String(error), "err");
  }
});

document.getElementById("import").addEventListener("click", () => {
  document.getElementById("importFile").click();
});

document.getElementById("importFile").addEventListener("change", async (event) => {
  const file = event.target.files && event.target.files[0];
  if (!file) return;
  try {
    const payload = JSON.parse(await file.text());
    const result = await send("vocab:import", { payload });
    setBackupStatus(`Imported ${result.entries} source(s).`, "ok");
  } catch (error) {
    setBackupStatus(String(error), "err");
  } finally {
    event.target.value = "";
  }
});
