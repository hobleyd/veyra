// Tests how the Chromecast page reads the phone's messages: node --test
// tools/cast_test.js. (The slideshow's own tests are in prism/tests.)
"use strict";
const test = require("node:test");
const assert = require("node:assert");
const { Parts } = require("../docs/cast/parts.js");

test("parts go back together in any order, and bad ones are ignored", () => {
  const parts = new Parts();
  const text = JSON.stringify({ type: "photo", jpeg: "abc" });
  assert.strictEqual(parts.add({ id: 1, i: 1, n: 2, d: text.slice(9) }), null);
  assert.strictEqual(parts.add({ id: 2, i: 5, n: 2, d: "x" }), null);
  assert.strictEqual(parts.add({ id: 2, i: 0, n: 1e9, d: "x" }), null);
  assert.deepStrictEqual(parts.add({ id: 1, i: 0, n: 2, d: text.slice(0, 9) }), { type: "photo", jpeg: "abc" });
});
