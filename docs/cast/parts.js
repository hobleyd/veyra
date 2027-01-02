"use strict";

// Puts messages back together: Cast limits each to 64 KB, so the phone sends
// big ones (photos) in parts, {id, i, n, d}.
class Parts {
  constructor() { this.waiting = new Map(); }
  // The whole message, once its last part is in.
  add(part) {
    const { id, i, n, d } = part;
    if (!Number.isInteger(n) || n < 1 || n > 400 || !Number.isInteger(i) || i < 0 || i >= n || typeof d !== "string") return null;
    let parts = this.waiting.get(id);
    if (!parts) {
      parts = new Map();
      this.waiting.set(id, parts);
      // One that never finishes (the phone went away) is dropped in time.
      if (this.waiting.size > 6) this.waiting.delete(this.waiting.keys().next().value);
    }
    parts.set(i, d);
    if (parts.size < n) return null;
    this.waiting.delete(id);
    return JSON.parse(Array.from({ length: n }, (_, k) => parts.get(k)).join(""));
  }
}

if (typeof module !== "undefined") module.exports = { Parts };
