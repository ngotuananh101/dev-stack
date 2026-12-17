"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const { fixtureDir, loadUpdater, plain, response } = require("./updater_test_helpers.cjs");

const releases = [
  { version: "v27.0.0-alpha.0.3.0", files: ["win-x64-zip", "linux-x64"], lts: false },
  { version: "v26.15.0", files: ["win-x64-zip", "linux-x64"], lts: "Lithium" },
  { version: "v25.9.0", files: ["win-x64-msi"], lts: false },
  { version: "v24.15.0", files: ["win-x64-zip"], lts: "Krypton" },
  { version: "v23.11.1", files: ["linux-x64"], lts: false },
];

const cases = [
  ["Windows", {
    "26.15.0": "https://nodejs.org/dist/v26.15.0/node-v26.15.0-win-x64.zip",
    "24.15.0": "https://nodejs.org/dist/v24.15.0/node-v24.15.0-win-x64.zip",
  }, { "26.15.0": "Lithium", "24.15.0": "Krypton" }],
  ["Linux", {
    "26.15.0": "https://nodejs.org/dist/v26.15.0/node-v26.15.0-linux-x64.tar.gz",
    "23.11.1": "https://nodejs.org/dist/v23.11.1/node-v23.11.1-linux-x64.tar.gz",
  }, { "26.15.0": "Lithium" }],
];

for (const [platform, versions, ltsLabels] of cases) {
  test(`Node.js ${platform} publishes only stable releases with the required archive`, async (t) => {
    const u = loadUpdater(async (url) => {
      assert.equal(url, "https://nodejs.org/download/release/index.json");
      return response(releases);
    }, fixtureDir(t));
    const uFetchers = platform === "Windows" ? u.fetchersWindows : u.fetchersLinux;
    const app = { id: "nodejs" };
    u.applyFetchedVersions(app, await uFetchers.nodejs());

    assert.deepEqual(Object.keys(app.versions), Object.keys(versions));
    assert.deepEqual(plain(app.versions), versions);
    assert.deepEqual(plain(app.lts_labels), ltsLabels);
  });
}

test("Node.js fallback removes cached prereleases and their labels", (t) => {
  const u = loadUpdater(undefined, fixtureDir(t));
  const app = { id: "nodejs" };
  const stableUrl = "https://nodejs.org/dist/v26.15.0/node-v26.15.0-linux-x64.tar.gz";
  u.applyFallbackVersions(app, { apps: [{
    id: "nodejs",
    versions: {
      "27.0.0-alpha.0.3.0": "https://nodejs.org/dist/v27.0.0-alpha.0.3.0/node-v27.0.0-alpha.0.3.0-linux-x64.tar.gz",
      "26.15.0": stableUrl,
    },
    lts_labels: { "27.0.0-alpha.0.3.0": "LTS", "26.15.0": "Lithium" },
  }] });

  assert.deepEqual(plain(app.versions), { "26.15.0": stableUrl });
  assert.deepEqual(plain(app.lts_labels), { "26.15.0": "Lithium" });
});
