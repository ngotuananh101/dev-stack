"use strict";

const assert = require("node:assert/strict");
const { spawnSync } = require("node:child_process");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const { fixtureDir } = require("./updater_test_helpers.cjs");

const offlinePreload = `
globalThis.fetch = async () => ({ ok: false, status: 503, json: async () => [] });
const write = process.stderr.write.bind(process.stderr);
// Model a piped error reporter that finishes writing on a later turn.
process.stderr.write = (...args) => {
  setImmediate(() => write(...args));
  return true;
};
`;

test("the updater CLI exits nonzero and lets its fatal error reach stderr", (t) => {
  const dir = fixtureDir(t);
  const cli = path.join(dir, "update.js");
  const preload = path.join(dir, "offline.cjs");
  fs.copyFileSync("assets/data/update.js", cli);
  fs.writeFileSync(preload, offlinePreload);

  const result = spawnSync(process.execPath, ["--require", preload, cli], {
    encoding: "utf8",
    env: {},
    timeout: 5000,
  });

  assert.ifError(result.error);
  assert.equal(result.status, 1, result.stderr);
  assert.match(result.stderr, /Builder release index returned HTTP 503/);
});
