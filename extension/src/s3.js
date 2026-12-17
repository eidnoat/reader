/**
 * Minimal S3 client (SigV4) for the extension.
 *
 * Runs in the service worker because content scripts are bound by the host
 * page's origin. Uses `crypto.subtle` for SHA-256/HMAC, so no third-party
 * crypto dependency is needed.
 *
 * Only what the vocabulary sync touches is implemented: GetObject, PutObject and
 * ListObjectsV2. The canonical-request layout mirrors `reader-sync::s3` so both
 * signers produce identical signatures for the same request.
 */

const ALGORITHM = "AWS4-HMAC-SHA256";
const SERVICE = "s3";
const UNSIGNED_PAYLOAD = "UNSIGNED-PAYLOAD";

/** The folder the reader nests its sync data under, inside the user's prefix. */
export const SYNC_ROOT_FOLDER = "Reader";

const encoder = new TextEncoder();

function hex(buffer) {
  return [...new Uint8Array(buffer)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function responseHeader(response, name) {
  const headers = response && response.headers;
  if (!headers) return null;
  if (typeof headers.get === "function") return headers.get(name);
  const lower = name.toLowerCase();
  for (const key of Object.keys(headers)) {
    if (key.toLowerCase() === lower) return headers[key];
  }
  return null;
}

async function sha256Hex(data) {
  const bytes = typeof data === "string" ? encoder.encode(data) : data;
  return hex(await crypto.subtle.digest("SHA-256", bytes));
}

async function hmac(key, data) {
  const cryptoKey = await crypto.subtle.importKey(
    "raw",
    typeof key === "string" ? encoder.encode(key) : key,
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  return crypto.subtle.sign("HMAC", cryptoKey, typeof data === "string" ? encoder.encode(data) : data);
}

/** RFC 3986 escaping, matching the Rust client's `S3_SEGMENT` set. */
function encodeSegment(value) {
  return encodeURIComponent(value).replace(
    /[!'()*]/g,
    (c) => `%${c.charCodeAt(0).toString(16).toUpperCase()}`,
  );
}

/** `20130524T000000Z` + `20130524`. */
function amzTimestamp(date = new Date()) {
  const iso = date.toISOString().replace(/[-:]/g, "").replace(/\.\d{3}/, "");
  return { amzDate: iso, dateStamp: iso.slice(0, 8) };
}

export class S3Client {
  constructor({ endpoint, region, bucket, accessKey, secretKey, rootPath = "" }) {
    if (!endpoint || !accessKey || !secretKey) {
      throw new Error("S3 sync needs an endpoint and credentials");
    }
    // An empty bucket means the default, matching `effective_s3_bucket`.
    bucket = (bucket || "").trim().replace(/^\/+|\/+$/g, "") || "reader";
    const url = new URL(endpoint);
    this.scheme = url.protocol.replace(":", "");
    this.host = url.hostname;
    this.port = url.port || null;
    this.basePath = url.pathname.replace(/^\/+|\/+$/g, "");
    this.region = region || "auto";
    this.bucket = bucket;
    this.accessKey = accessKey;
    this.secretKey = secretKey;
    this.rootPath = rootPath.replace(/^\/+|\/+$/g, "");
    // A custom endpoint almost always wants path-style addressing.
    this.pathStyle = !url.hostname.endsWith(".amazonaws.com");
  }

  get hostHeader() {
    const host = this.pathStyle ? this.host : `${this.bucket}.${this.host}`;
    return this.port ? `${host}:${this.port}` : host;
  }

  /** Object key for a sync-relative path (`books/web:x.com/state.json`). */
  /**
   * Full object key for a path relative to the sync root.
   *
   * The reader nests everything under a fixed folder inside the configured
   * prefix (`reader_sync::build_sync_base_path`), so its key is
   * `<rootPath>/Reader/books/...`. Writing to `<rootPath>/books/...` produced
   * objects the apps never look at, and is why neither side could see the
   * other's words.
   */
  objectKey(path) {
    const clean = path.replace(/^\/+/, "");
    const segments = [this.rootPath, SYNC_ROOT_FOLDER, clean].filter(Boolean);
    return segments.join("/");
  }

  /**
   * Request path for a key.
   *
   * Bucket-scoped operations (ListObjectsV2) pass no key: the prefix belongs in
   * the `prefix` query parameter, not in the path. Treating `rootPath` as a key
   * here sent list requests to `/bucket/Reader`, which only ever 404s.
   */
  canonicalUri(path) {
    const segments = [];
    if (this.basePath) segments.push(...this.basePath.split("/").filter(Boolean).map(encodeSegment));
    if (this.pathStyle) segments.push(encodeSegment(this.bucket));

    const clean = (path || "").replace(/^\/+/, "");
    if (clean) {
      const key = this.objectKey(clean);
      segments.push(...key.split("/").filter(Boolean).map(encodeSegment));
    }
    return `/${segments.join("/")}`;
  }

  async sign({ method, path, query = [], body = null, now = new Date() }) {
    const { amzDate, dateStamp } = amzTimestamp(now);
    const payloadHash = body == null ? await sha256Hex("") : await sha256Hex(body);

    const canonicalQuery = query
      .map(([k, v]) => [encodeSegment(k), encodeSegment(v)])
      .sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : a[1] < b[1] ? -1 : 1))
      .map(([k, v]) => `${k}=${v}`)
      .join("&");

    const canonicalHeaders =
      `host:${this.hostHeader}\n` +
      `x-amz-content-sha256:${payloadHash}\n` +
      `x-amz-date:${amzDate}\n`;
    const signedHeaders = "host;x-amz-content-sha256;x-amz-date";
    const canonicalUri = this.canonicalUri(path);

    const canonicalRequest = [
      method,
      canonicalUri,
      canonicalQuery,
      canonicalHeaders,
      signedHeaders,
      payloadHash,
    ].join("\n");

    const scope = `${dateStamp}/${this.region}/${SERVICE}/aws4_request`;
    const stringToSign = [
      ALGORITHM,
      amzDate,
      scope,
      await sha256Hex(canonicalRequest),
    ].join("\n");

    const kDate = await hmac(`AWS4${this.secretKey}`, dateStamp);
    const kRegion = await hmac(kDate, this.region);
    const kService = await hmac(kRegion, SERVICE);
    const kSigning = await hmac(kService, "aws4_request");
    const signature = hex(await hmac(kSigning, stringToSign));

    const url =
      `${this.scheme}://${this.hostHeader}${canonicalUri}` +
      (canonicalQuery ? `?${canonicalQuery}` : "");

    return {
      url,
      headers: {
        "x-amz-content-sha256": payloadHash,
        "x-amz-date": amzDate,
        authorization: `${ALGORITHM} Credential=${this.accessKey}/${scope}, SignedHeaders=${signedHeaders}, Signature=${signature}`,
      },
    };
  }

  async request(method, path, { query, body, contentType, headers: extraHeaders } = {}) {
    const signed = await this.sign({ method, path, query, body });
    const headers = { ...signed.headers, ...(extraHeaders || {}) };
    if (contentType) headers["content-type"] = contentType;
    const init = { method, headers };
    if (body != null) init.body = body;
    return fetch(signed.url, init);
  }

  /**
   * Object body plus its ETag, or a not-found/not-modified marker.
   *
   * Conditional GETs only send `If-None-Match` when a cached ETag is supplied.
   * The response ETag needs `Access-Control-Expose-Headers: ETag` in the
   * bucket's CORS policy to be readable from an extension origin.
   */
  async getWithEtag(path, { ifNoneMatch = null } = {}) {
    const headers = {};
    if (ifNoneMatch) headers["if-none-match"] = ifNoneMatch;
    const response = await this.request("GET", path, { headers });
    if (response.status === 304) {
      return {
        status: "notModified",
        etag: responseHeader(response, "etag") || ifNoneMatch,
      };
    }
    if (response.status === 404) return { status: "notFound", etag: null };
    if (!response.ok) {
      throw new Error(`S3 GET ${path}: HTTP ${response.status}`);
    }
    return {
      status: "found",
      body: await response.text(),
      etag: responseHeader(response, "etag"),
    };
  }

  /** Object bytes, or `null` when the key does not exist. */
  async get(path) {
    const result = await this.getWithEtag(path);
    return result.status === "found" ? result.body : null;
  }

  /**
   * PUT with optional preconditions.
   *
   * `ifMatch` protects an update to an existing object; `ifNoneMatch: "*"`
   * protects creation against another device creating it first. A 412 becomes
   * an error marked `preconditionFailed` so callers can re-read and retry.
   */
  async put(
    path,
    text,
    contentType = "application/json",
    { ifMatch = null, ifNoneMatch = null } = {},
  ) {
    const headers = {};
    if (ifMatch) headers["if-match"] = ifMatch;
    if (ifNoneMatch) headers["if-none-match"] = ifNoneMatch;
    const response = await this.request("PUT", path, {
      body: text,
      contentType,
      headers,
    });
    if (response.status === 412) {
      const error = new Error(`S3 PUT ${path}: precondition failed (HTTP 412)`);
      error.status = 412;
      error.preconditionFailed = true;
      throw error;
    }
    if (!response.ok) {
      throw new Error(`S3 PUT ${path}: HTTP ${response.status}`);
    }
    return { etag: responseHeader(response, "etag") };
  }

  async delete(path) {
    const response = await this.request("DELETE", path);
    if (response.status === 404 || response.ok) return;
    throw new Error(`S3 DELETE ${path}: HTTP ${response.status}`);
  }

  /** Keys under `prefix`, following continuation tokens. */
  async list(prefix) {
    const keys = [];
    let token = null;
    for (let page = 0; page < 200; page += 1) {
      const query = [["list-type", "2"]];
      if (prefix) query.push(["prefix", this.objectKey(prefix)]);
      if (token) query.push(["continuation-token", token]);
      const response = await this.request("GET", "", { query });
      if (response.status === 404) return [];
      if (!response.ok) {
        throw new Error(`S3 LIST ${prefix}: HTTP ${response.status}`);
      }
      const xml = await response.text();
      for (const match of xml.matchAll(/<Key>([^<]+)<\/Key>/g)) {
        keys.push(match[1]);
      }
      const next = xml.match(/<NextContinuationToken>([^<]+)<\/NextContinuationToken>/);
      token = next ? next[1] : null;
      if (!token) break;
    }
    return keys;
  }

  /**
   * Verifies the endpoint, credentials and prefix actually work.
   *
   * Mirrors `reader-sync::s3::test_connection`: a single-object listing under the
   * configured prefix. Listing is used rather than a HEAD on a made-up key
   * because a missing key also returns 404, so a HEAD cannot tell "wrong
   * credentials" from "nothing stored yet".
   */
  async testConnection() {
    const query = [["list-type", "2"], ["max-keys", "1"]];
    // Probe the same folder a real sync writes to, including the sync root.
    const prefix = `${this.objectKey("")}/`;
    query.push(["prefix", prefix]);
    const response = await this.request("GET", "", { query });
    if (response.ok) return { ok: true };
    const body = await response.text().catch(() => "");
    return { ok: false, status: response.status, body };
  }

  /**
   * Verifies write/delete permission with a small probe object, then removes it.
   *
   * Listing only proves read access; a read-only key would save successfully
   * and then fail on every sync.
   */
  async testWrite() {
    const suffix =
      globalThis.crypto && typeof globalThis.crypto.randomUUID === "function"
        ? globalThis.crypto.randomUUID()
        : `${Date.now()}-${Math.random().toString(16).slice(2)}`;
    const probe = `.reader-write-probe-${suffix}`;
    const put = await this.request("PUT", probe, {
      body: "reader-write-probe",
      contentType: "text/plain",
    });
    if (!put.ok) {
      const body = await put.text().catch(() => "");
      return { ok: false, status: put.status, body };
    }
    if (!responseHeader(put, "etag")) {
      return {
        ok: false,
        error:
          "Write check succeeded, but the ETag response header is not readable. " +
          "Add ETag to the bucket's CORS Access-Control-Expose-Headers.",
      };
    }
    const del = await this.request("DELETE", probe);
    if (!del.ok && del.status !== 404) {
      const body = await del.text().catch(() => "");
      return { ok: false, status: del.status, body };
    }
    return { ok: true };
  }

  /**
   * Every book id present under the remote `books/` prefix.
   *
   * That includes the reader's own books, not only the browser's `web:` site
   * books: a word collected in the app is stored in its book's `state.json`, so
   * skipping non-web ids is why those words never reached the browser.
   *
   * The prefix is stripped before matching so a deeper path that merely
   * *contains* `/books/` is not mistaken for one, which matches the strict
   * `books/<id>/state.json` shape `reader-sync::s3` expects.
   */
  async listBookIds() {
    // `list` returns full keys; the prefix now includes the sync folder.
    const keys = await this.list("books/");
    const prefix = this.objectKey("");
    const ids = new Set();
    for (const key of keys) {
      const relative = key.startsWith(`${prefix}/`) ? key.slice(prefix.length + 1) : key;
      const match = /^books\/([^/]+)\/state\.json$/.exec(relative);
      if (!match) continue;
      ids.add(match[1]);
    }
    return [...ids];
  }
}

export { UNSIGNED_PAYLOAD, sha256Hex, amzTimestamp, encodeSegment };
