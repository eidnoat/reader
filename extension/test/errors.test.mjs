// Error text must stay readable: Chrome rejects with DOMException, and
// `String(new DOMException(...))` is "[object DOMException]" -- which is how a
// real failure reached the console as an unreadable blob.

import { test } from "node:test";
import assert from "node:assert/strict";
import { describeError } from "../src/errors.js";

class DomException extends Error {
  constructor(message) {
    super(message);
    this.name = "DOMException";
  }
}

test("a DOMException keeps its message", () => {
  const text = describeError(new DomException("Could not establish connection."));
  assert.match(text, /DOMException/);
  assert.match(text, /Could not establish connection/);
  assert.doesNotMatch(text, /\[object/);
});

test("a plain Error yields just its message", () => {
  assert.equal(describeError(new Error("boom")), "boom");
});

test("strings pass through", () => {
  assert.equal(describeError("plain failure"), "plain failure");
});

test("nothing useful still produces something", () => {
  assert.equal(describeError(null), "unknown error");
  assert.equal(describeError(undefined), "unknown error");
  assert.ok(describeError({}).length > 0);
});
