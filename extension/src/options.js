/** Settings dialog: reads and writes the sync configuration via the worker. */

const FIELDS = ["endpoint", "region", "bucket", "rootPath", "accessKey", "secretKey"];

const statusEl = document.getElementById("status");
const lastSyncEl = document.getElementById("lastSync");
const enabledEl = document.getElementById("enabled");
const syncDetailsEl = document.getElementById("syncDetails");
const backendStatusEl = document.getElementById("backendStatus");
const saveEl = document.getElementById("save");
const bucketHintEl = document.getElementById("bucketHint");
const bucketEl = document.getElementById("bucket");
const missingHintEl = document.getElementById("missingHint");
const confirmOverlay = document.getElementById("confirmDisable");

/** The configuration that is actually saved and active, if any. */
let savedSettings = null;

/**
 * Fields with no sensible default.
 *
 * Bucket is deliberately absent: the reader falls back to "reader"
 * (`effective_s3_bucket`), so an empty box is a valid choice rather than
 * something to block on.
 */
const REQUIRED = ["endpoint", "accessKey", "secretKey"];

/** Matches `DEFAULT_S3_BUCKET` in reader-model. */
const DEFAULT_BUCKET = "reader";

// ---- section navigation, two-column dialog ---------------------------------

const SECTIONS = { sync: "Cloud Sync", backup: "Backup" };

/**
 * Shows one settings section and marks its navigation item.
 *
 * Two sections is not enough to justify a router, so this toggles the panels in
 * place; the page keeps the same ids the rest of the script already reads.
 */
function showSection(name) {
  const target = Object.prototype.hasOwnProperty.call(SECTIONS, name) ? name : "sync";
  for (const item of document.querySelectorAll(".nav-item")) {
    if (item.dataset.section === target) item.setAttribute("aria-current", "page");
    else item.removeAttribute("aria-current");
  }
  for (const key of Object.keys(SECTIONS)) {
    document.getElementById(`panel-${key}`).hidden = key !== target;
  }
  document.getElementById("sectionTitle").textContent = SECTIONS[target];
}

for (const item of document.querySelectorAll(".nav-item")) {
  item.addEventListener("click", () => showSection(item.dataset.section));
}
showSection("sync");

/** Chrome rejects with DOMException too; String() hides its message. */
function describeError(error) {
  if (!error) return "unknown error";
  const name = error.name && error.name !== "Error" ? `${error.name}: ` : "";
  return error.message ? `${name}${error.message}` : String(error);
}

function fieldValue(id) {
  return (document.getElementById(id).value || "").trim();
}

/**
 * Applies the enabled/complete state to the whole card.
 *
 * Follows the native cloud-sync screen: the switch is only honoured once every
 * required field is filled, the fields dim and disable instead of disappearing,
 * and Save is disabled rather than failing on click.
 */
function syncStateChanged() {
  const complete = REQUIRED.every((id) => fieldValue(id));
  // Turning the switch on with fields still blank leaves it visually on, but
  // nothing is enabled until the form is complete.
  const on = enabledEl.checked;
  const active = on && complete;

  syncDetailsEl.dataset.off = String(!on);
  for (const input of syncDetailsEl.querySelectorAll("input")) {
    input.disabled = !on;
  }
  saveEl.disabled = !active;

  // An empty bucket is not a gap to fill: it means the default. The hint names
  // that value and disappears once one is typed, so the reader always knows
  // which bucket will be used without the label turning into the value itself.
  const typedBucket = fieldValue("bucket");
  bucketHintEl.hidden = Boolean(typedBucket);
  if (!typedBucket) bucketHintEl.textContent = `Defaults to “${DEFAULT_BUCKET}” when empty.`;

  // Say why Save is unavailable, so a grey button reads as conditional rather
  // than broken. Kept separate from `#status`, which reports save results.
  const missing = missingFields();
  missingHintEl.hidden = !(on && missing);
  if (on && missing) missingHintEl.textContent = `Fill in ${missing} to save.`;

  // Only two states exist: active (a saved configuration) or off. Edits that
  // have not been saved do not change the status line.
  backendStatusEl.textContent = savedSettings ? `● ${backendLabel(savedSettings)}` : "● Off";
  backendStatusEl.dataset.active = String(Boolean(savedSettings));
}

/** Field names still empty, for the "what is missing" hint. */
function missingFields() {
  const labels = { endpoint: "Endpoint", accessKey: "Access key", secretKey: "Secret key" };
  const missing = REQUIRED.filter((id) => !fieldValue(id)).map((id) => labels[id] || id);
  if (missing.length <= 1) return missing.join("");
  return `${missing.slice(0, -1).join(", ")} and ${missing[missing.length - 1]}`;
}

/** `S3 · host / bucket`, mirroring the reader's "● provider · endpoint" line. */
function backendLabel(settings = {}) {
  const bucket = settings.bucket || DEFAULT_BUCKET;
  let host = settings.endpoint || "";
  try {
    host = new URL(host).host || host;
  } catch {
    /* keep the raw text; the verify step will report the problem */
  }
  return ["S3", host, bucket].filter(Boolean).join(" · ");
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
    // Blank means the default, exactly as `effective_s3_bucket` treats it.
    bucket: document.getElementById("bucket").value.trim() || DEFAULT_BUCKET,
    // The reader defaults root_path to "/" and appends its own Reader folder.
    rootPath: document.getElementById("rootPath").value.trim() || "/",
    accessKey: document.getElementById("accessKey").value.trim(),
    secretKey: document.getElementById("secretKey").value,
  };
  return settings;
}

function fillForm(settings) {
  // Off is the absence of a configuration: reset every field, including the
  // bucket and root path, so enabling again starts from a clean form.
  const complete = Boolean(
    settings && settings.enabled && REQUIRED.every((id) => String(settings[id] || "").trim()),
  );
  const active = complete ? settings : null;
  savedSettings = active;
  enabledEl.checked = Boolean(active);
  document.getElementById("endpoint").value = (settings && settings.endpoint) || "";
  document.getElementById("region").value = (settings && settings.region) || "auto";
  document.getElementById("bucket").value = (settings && settings.bucket) || "";
  document.getElementById("rootPath").value = (settings && settings.rootPath) || "/";
  document.getElementById("accessKey").value = (settings && settings.accessKey) || "";
  document.getElementById("secretKey").value = (settings && settings.secretKey) || "";
  syncStateChanged();
}

/** Summary line under Save; empty when there is nothing worth saying. */
function describeLastSync(last) {
  if (!last) return "";
  // "Skipped (sync disabled)" says nothing the switch does not already show.
  if (last.skipped) return "";
  const when = new Date(last.at).toLocaleString();
  if (last.error) return `Failed at ${when}: ${last.error}`;
  const books = last.books || [];
  const pulled = books.filter((b) => b.pulled).length;
  const pushed = books.filter((b) => b.pushed).length;
  const words = last.statuses ? last.statuses.total : 0;
  const failures = last.failures || [];
  const base = `Last sync ${when}: ${books.length} site(s), ${pulled} updated locally, ${pushed} uploaded, ${words} word statuses.`;
  if (!failures.length) return base;
  const first = failures[0] && failures[0].error ? ` (${failures[0].error})` : "";
  return `${base} ${failures.length} failure(s)${first}.`;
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

// The vocabulary page calls this each time the dialog is opened, so a sync
// that finished while it was closed is reflected in the form.
window.refreshSettings = refresh;

document.getElementById("save").addEventListener("click", async () => {
  const settings = readForm();
  if (settings.enabled && REQUIRED.some((id) => !settings[id])) {
    setStatus("Endpoint and credentials are required.", "err");
    return;
  }

  const button = document.getElementById("save");
  saveEl.disabled = true;
  setStatus("Checking the connection…");

  try {
    const result = await send("vocab:saveSyncSettings", { settings });
    if (!result.saved) {
      // Nothing was stored: leave the draft (and switch) in place so the user
      // can fix the field, while the status line keeps showing the saved state.
      setStatus(`Not saved. ${result.error}`, "err");
      return;
    }
    // Name the bucket that is now in effect, so a change is verifiable rather
    // than something the reader has to infer from where the objects appear.
    const bucket = (result.active && result.active.bucket) || settings.bucket;
    setStatus(
      settings.enabled
        ? result.switched
          ? `Connected. Now syncing to “${bucket}”.`
          : `Connected and saved (bucket “${bucket}”).`
        : "Saved. Turn sync on to start.",
      "ok",
    );
    await refresh();
  } catch (error) {
    setStatus(`Not saved. ${describeError(error)}`, "err");
  } finally {
    // `refresh()` normally restores this; the early returns above do not.
    syncStateChanged();
  }
});

// The switch and every field feed the same state, so Save enables exactly when
// the form is complete and sync is on.
/**
 * Turning sync off is destructive and always asks first.
 *
 * The switch stays on until the confirmation resolves; cancelling leaves the
 * current draft untouched. Confirming deletes the saved configuration and the
 * stored credential, then resets the form so enabling again starts from blank.
 */
function openDisableConfirm() {
  confirmOverlay.hidden = false;
}

function closeDisableConfirm() {
  confirmOverlay.hidden = true;
}

async function confirmDisableSync() {
  closeDisableConfirm();
  try {
    await send("vocab:clearSyncSettings");
  } catch (error) {
    setStatus(`Could not turn sync off. ${describeError(error)}`, "err");
    return;
  }
  fillForm(null);
  lastSyncEl.textContent = "";
  setStatus("Cloud sync turned off. The saved configuration was deleted.", "ok");
}

document.getElementById("confirmDisableCancel").addEventListener("click", closeDisableConfirm);
document.getElementById("confirmDisableOk").addEventListener("click", confirmDisableSync);
confirmOverlay.addEventListener("click", (event) => {
  if (event.target === confirmOverlay) closeDisableConfirm();
});

enabledEl.addEventListener("change", () => {
  if (enabledEl.checked) {
    syncStateChanged();
    return;
  }
  // Keep the switch visually on while the confirmation dialog is open.
  enabledEl.checked = true;
  syncStateChanged();
  openDisableConfirm();
});
for (const id of REQUIRED) {
  document.getElementById(id).addEventListener("input", syncStateChanged);
}
bucketEl.addEventListener("input", syncStateChanged);
syncStateChanged();

// Populate the form from storage. Without this the page opened with every
// field blank while the word book, which does load its settings, still showed a
// Sync button -- the two halves of the same configuration disagreed.
refresh().catch((error) => setStatus(describeError(error), "err"));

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
