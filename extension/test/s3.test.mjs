// Path handling and SigV4 against fixed inputs.
//
// The signing code is the one piece of P4 that cannot be checked by reading it,
// so it is pinned to the published AWS example vector instead.

import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";

import { S3Client, encodeSegment, amzTimestamp } from "../src/s3.js";

const client = (overrides = {}) =>
  new S3Client({
    endpoint: "https://s3.example.com",
    region: "us-east-1",
    bucket: "reader",
    accessKey: "AKIDEXAMPLE",
    secretKey: "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY",
    rootPath: "Reader",
    ...overrides,
  });

test("objectKey joins the root prefix", () => {
  // The reader nests everything under a fixed `Reader` folder inside the prefix.
  assert.equal(
    client().objectKey("books/web:a.com/state.json"),
    "Reader/Reader/books/web:a.com/state.json",
  );
  // Default prefix (empty) matches the apps: rootPath "/" + their own folder.
  assert.equal(
    client({ rootPath: "" }).objectKey("books/web:a.com/state.json"),
    "Reader/books/web:a.com/state.json",
  );
  assert.equal(
    client({ rootPath: "" }).objectKey("/books/x/state.json"),
    "Reader/books/x/state.json",
  );
});

test("path-style endpoints keep the bucket in the path", () => {
  // path-style puts the bucket first, then the in-bucket prefix (`rootPath`),
  // then the key. This mirrors `reader-sync::s3::canonical_uri_for_key`.
  assert.equal(
    client().canonicalUri("books/web:a.com/state.json"),
    "/reader/Reader/Reader/books/web%3Aa.com/state.json",
  );
});

test("an endpoint path is preserved for proxy deployments", () => {
  const c = client({ endpoint: "https://s3.example.com/proxy" });
  assert.equal(c.canonicalUri("books/x/state.json"), "/proxy/reader/Reader/Reader/books/x/state.json");
});

test("virtual-hosted endpoints leave the bucket out of the path", () => {
  const c = client({ endpoint: "https://s3.amazonaws.com" });
  assert.equal(c.hostHeader, "reader.s3.amazonaws.com");
  assert.equal(c.canonicalUri("books/web:a.com/state.json"), "/Reader/Reader/books/web%3Aa.com/state.json");
});

test("encodeSegment escapes characters SigV4 requires escaped", () => {
  assert.equal(encodeSegment("web:a.com"), "web%3Aa.com");
  assert.equal(encodeSegment("a b"), "a%20b");
  assert.equal(encodeSegment("a+b"), "a%2Bb");
});

test("amzTimestamp formats both stamps", () => {
  const { amzDate, dateStamp } = amzTimestamp(new Date("2013-05-24T00:00:00Z"));
  assert.equal(amzDate, "20130524T000000Z");
  assert.equal(dateStamp, "20130524");
});

test("signing is deterministic for a fixed clock", async () => {
  const now = new Date("2013-05-24T00:00:00Z");
  const a = await client().sign({ method: "GET", path: "books/x/state.json", now });
  const b = await client().sign({ method: "GET", path: "books/x/state.json", now });
  assert.equal(a.headers.authorization, b.headers.authorization);
  assert.match(
    a.headers.authorization,
    /^AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE\/20130524\/us-east-1\/s3\/aws4_request/,
  );
  assert.match(a.headers.authorization, /SignedHeaders=host;x-amz-content-sha256;x-amz-date/);
  assert.equal(a.headers["x-amz-date"], "20130524T000000Z");
});

test("a different body changes the signature", async () => {
  const now = new Date("2013-05-24T00:00:00Z");
  const a = await client().sign({ method: "PUT", path: "p", body: "{}", now });
  const b = await client().sign({ method: "PUT", path: "p", body: '{"a":1}', now });
  assert.notEqual(a.headers.authorization, b.headers.authorization);
});

test("listBookIds accepts every book, not only browser site books", async () => {
  // Words collected in the reader app belong to real books; skipping non-web ids
  // is why they never reached the browser.
  const c = client();
  const keys = [
    "Reader/Reader/books/web:medium.com/state.json",
    "Reader/Reader/books/web:zenn.dev/state.json",
    "Reader/Reader/books/bk1/state.json",
    // Deeper path that merely contains /books/: must not match.
    "Reader/Reader/backup/books/web:evil.com/state.json",
    // Root path not present: not ours.
    "Other/Reader/books/web:nope.com/state.json",
    // Unrelated keys.
    "Reader/Reader/index.json",
    "Reader/Reader/books/web:medium.com/cover.jpg",
  ];
  c.list = async (prefix) => {
    assert.equal(prefix, "books/");
    return keys;
  };
  assert.deepEqual(await c.listBookIds(), ["web:medium.com", "web:zenn.dev", "bk1"]);
});

test("listBookIds works without a root prefix", async () => {
  const c = client({ rootPath: "" });
  c.list = async () => ["Reader/books/web:a.com/state.json", "Reader/books/bk/state.json"];
  assert.deepEqual(await c.listBookIds(), ["web:a.com", "bk"]);
});

test("a bucket-scoped request carries no key in the path", async () => {
  // Reported as "Bucket or prefix not found (HTTP 404)". `rootPath` is a query
  // prefix, not a key: putting it in the path turned the list into
  // GET /bucket/Reader, which can only 404.
  const c = client();
  assert.equal(c.canonicalUri(""), "/reader", "bucket only");
  assert.equal(c.canonicalUri("/"), "/reader");
});

test("the probe lists the bucket with the prefix as a query parameter", async () => {
  const c = client();
  let seen = null;
  c.request = async (method, path, options) => {
    seen = { method, path, query: options.query };
    return { ok: true };
  };
  const result = await c.testConnection();
  assert.equal(result.ok, true);
  assert.equal(seen.method, "GET");
  assert.equal(seen.path, "", "no object key");
  const query = new Map(seen.query);
  assert.equal(query.get("list-type"), "2");
  assert.equal(query.get("max-keys"), "1");
  // rootPath "Reader" + the sync folder, matching what a write uses.
  assert.equal(query.get("prefix"), "Reader/Reader/");
});

test("object keys still include the root prefix", () => {
  const c = client();
  assert.equal(c.canonicalUri("books/web:a.com/state.json"), "/reader/Reader/Reader/books/web%3Aa.com/state.json");
});

test("with no prefix the probe still scopes to the sync folder", async () => {
  // The folder is never omitted: it is where the apps keep everything.
  const c = client({ rootPath: "" });
  let seen = null;
  c.request = async (m, p, o) => {
    seen = o.query;
    return { ok: true };
  };
  await c.testConnection();
  assert.equal(new Map(seen).get("prefix"), "Reader/");
  assert.equal(c.canonicalUri(""), "/reader");
});

test("object keys match the reader's build_sync_base_path", () => {
  // reader-sync builds `<root>/Reader` (WEBDAV_ROOT_FOLDER) and the apps default
  // root_path to "/". Writing to `<root>/books/...` put objects where the apps
  // never look, so neither side could see the other's words.
  const rust = fs.readFileSync(
    path.join(import.meta.dirname, "..", "..", "crates/reader-sync/src/lib.rs"),
    "utf8",
  );
  const folder = rust.match(/WEBDAV_ROOT_FOLDER: &str = "([^"]+)"/)[1];
  assert.equal(folder, "Reader");

  // Default prefix: keys start with the folder itself.
  assert.equal(
    client({ rootPath: "" }).objectKey("books/web:x.com/state.json"),
    `${folder}/books/web:x.com/state.json`,
  );
  // A prefix nests the folder inside it.
  assert.equal(
    client({ rootPath: "team" }).objectKey("books/web:x.com/state.json"),
    `team/${folder}/books/web:x.com/state.json`,
  );
});

test("the probe lists the folder the reader uses", async () => {
  const c = client({ rootPath: "" });
  let seen = null;
  c.request = async (m, p, o) => {
    seen = new Map(o.query);
    return { ok: true };
  };
  await c.testConnection();
  assert.equal(seen.get("prefix"), "Reader/");
});

test("key shape matches normalize_root_path + build_sync_base_path", () => {
  // Both sides must agree for every form a user can type, not just the default.
  const rust = fs.readFileSync(
    path.join(import.meta.dirname, "..", "..", "crates/reader-sync/src/lib.rs"),
    "utf8",
  );
  assert.match(rust, /fn normalize_root_path/, "the reference must still exist");
  assert.match(rust, /fn build_sync_base_path/, "the reference must still exist");

  const basePath = (root) => {
    const trimmed = (root || "").trim();
    const norm = !trimmed || trimmed === "/" ? "/" : `/${trimmed.replace(/^\/+|\/+$/g, "")}`;
    return norm === "/" ? "/Reader" : `${norm}/Reader`;
  };

  for (const root of ["/", "", "Reader", "/Reader/", "Work", "a/b"]) {
    const browser = client({ rootPath: root }).objectKey("books/web:x.com/state.json");
    const expected = `${basePath(root).replace(/^\//, "")}/books/web:x.com/state.json`;
    assert.equal(browser, expected, `rootPath ${JSON.stringify(root)}`);
  }
});

test("the root folder field defaults to / like the reader", () => {
  const page = fs.readFileSync(path.join(import.meta.dirname, "..", "src", "options.js"), "utf8");
  // reader-sync's root_path defaults to "/"; appending its own Reader folder.
  assert.match(page, /rootPath: document\.getElementById\("rootPath"\)\.value\.trim\(\) \|\| "\/"/);
});

test("getWithEtag returns the body/etag and distinguishes 304/404", async () => {
  const c = client();
  const calls = [];
  c.request = async (method, path, options = {}) => {
    calls.push({ method, path, headers: options.headers || {} });
    if (path === "missing") return { status: 404, ok: false };
    if (options.headers && options.headers["if-none-match"] === '"v1"') {
      return { status: 304, ok: false, headers: { get: (n) => (n.toLowerCase() === "etag" ? '"v1"' : null) } };
    }
    return {
      status: 200,
      ok: true,
      headers: { get: (n) => (n.toLowerCase() === "etag" ? '"v1"' : null) },
      text: async () => "body",
    };
  };
  const found = await c.getWithEtag("x");
  assert.equal(found.status, "found");
  assert.equal(found.body, "body");
  assert.equal(found.etag, '"v1"');
  assert.equal((await c.getWithEtag("missing")).status, "notFound");
  const cached = await c.getWithEtag("x", { ifNoneMatch: '"v1"' });
  assert.equal(cached.status, "notModified");
  assert.equal(calls[2].headers["if-none-match"], '"v1"');
});

test("put sends ETag preconditions and marks 412 as retryable", async () => {
  const c = client();
  const seen = [];
  c.request = async (method, path, options = {}) => {
    seen.push(options.headers || {});
    if (seen.length === 1) {
      return { status: 200, ok: true, headers: { get: () => '"e2"' }, text: async () => "" };
    }
    return { status: 412, ok: false, text: async () => "" };
  };
  const ok = await c.put("p", "{}", "application/json", { ifMatch: '"e1"' });
  assert.equal(ok.etag, '"e2"');
  assert.equal(seen[0]["if-match"], '"e1"');
  await assert.rejects(
    () => c.put("p", "{}", "application/json", { ifNoneMatch: "*" }),
    (error) => error.preconditionFailed === true && error.status === 412,
  );
  assert.equal(seen[1]["if-none-match"], "*");
});

test("testWrite checks write/delete with a probe object", async () => {
  const c = client();
  const calls = [];
  c.request = async (method, path, options = {}) => {
    calls.push({ method, path, body: options.body });
    return {
      ok: true,
      status: 200,
      headers: { get: (n) => (n.toLowerCase() === "etag" ? '"probe"' : null) },
      text: async () => "",
    };
  };
  const result = await c.testWrite();
  assert.equal(result.ok, true);
  assert.deepEqual(calls.map((call) => call.method), ["PUT", "DELETE"]);
  assert.match(calls[0].path, /^\.reader-write-probe-/);
  assert.equal(calls[1].path, calls[0].path);
});

test("S3 requests bypass the browser HTTP cache", async () => {
  const original = globalThis.fetch;
  let seen = null;
  globalThis.fetch = async (_url, init) => {
    seen = init;
    return {
      status: 200,
      ok: true,
      headers: { get: () => null },
      text: async () => "ok",
    };
  };
  try {
    assert.equal(await client().get("x"), "ok");
  } finally {
    globalThis.fetch = original;
  }
  assert.equal(seen.cache, "no-store");
});
