"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs/promises");
const path = require("node:path");
const test = require("node:test");
const { fixtureDir, loadUpdater, response } = require("./updater_test_helpers.cjs");

const api = "https://downloads.mongodb.org/current.json";
const base = "https://fastdl.mongodb.org/linux/mongodb-linux-x86_64";

function release(version, targets) {
  return {
    version,
    downloads: targets.map((target) => ({
      target, arch: "x86_64", edition: "targeted",
      archive: { url: `${base}-${target}-${version}.tgz` },
    })),
  };
}

async function generateMongoCatalog(t, versions, previousApp) {
  const dir = fixtureDir(t);
  const output = path.join(dir, "output.json");
  if (previousApp) await fs.writeFile(output, JSON.stringify({ apps: [previousApp] }));
  const u = loadUpdater(async (url) => {
    assert.equal(url, api);
    return response({ versions });
  }, dir);
  await u.updatePlatformCatalog({
    platformName: "Linux",
    baseApps: u.baseLinuxApps.filter((app) => app.id === "mongodb"),
    fetchers: u.fetchersLinux,
    outputFileName: "output.json",
    existingFileName: "seed.json",
  });
  return JSON.parse(await fs.readFile(output, "utf8")).apps[0];
}

test("MongoDB publishes only official Community archives available for each distro", async (t) => {
  const newest = release("9.0.9", ["ubuntu2204", "ubuntu2404", "debian12"]);
  newest.downloads.unshift(
    { target: "ubuntu2004", arch: "x86_64", edition: "enterprise", archive: { url: `${base}-ubuntu2004-9.0.9.tgz` } },
    { target: "ubuntu2004", arch: "x86_64", edition: "targeted", archive: { url: "https://downloads.mongodb.org/linux/mongodb-linux-x86_64-enterprise-ubuntu2004-9.0.9.tgz" } },
    { target: "ubuntu2004", arch: "aarch64", edition: "targeted", archive: { url: `${base}-ubuntu2004-9.0.9.tgz` } },
  );
  const older = release("9.0.8", ["ubuntu2004", "ubuntu2204", "ubuntu2404", "debian12"]);
  older.downloads[0].edition = "base";
  const app = await generateMongoCatalog(t, [newest, older, release("9.1.0-rc0", ["ubuntu2204"])]);

  assert.deepEqual(app.versions_by_distro, {
    ubuntu2004: { "9.0.8": `${base}-ubuntu2004-9.0.8.tgz` },
    ubuntu2204: { "9.0.9": `${base}-ubuntu2204-9.0.9.tgz` },
    ubuntu2404: { "9.0.9": `${base}-ubuntu2404-9.0.9.tgz` },
    debian12: { "9.0.9": `${base}-debian12-9.0.9.tgz` },
  });
  assert.deepEqual(app.versions, { "9.0.8": `${base}-{mongo_distro}-9.0.8.tgz` });
});

test("MongoDB preserves cached distro availability when the index has no matching archives", async (t) => {
  const cached = {
    id: "mongodb",
    versions: {},
    versions_by_distro: { ubuntu2404: { "9.0.9": `${base}-ubuntu2404-9.0.9.tgz` } },
  };
  const app = await generateMongoCatalog(t, [], cached);
  assert.deepEqual(app.versions_by_distro, cached.versions_by_distro);
});

test("MongoDB does not restore stale legacy URLs when new releases have partial distro coverage", async (t) => {
  const app = await generateMongoCatalog(t, [release("9.0.9", ["ubuntu2204"])], {
    id: "mongodb",
    versions: { "8.0.4": `${base}-{mongo_distro}-8.0.4.tgz` },
  });
  assert.deepEqual(app.versions, {});
  assert.deepEqual(app.versions_by_distro.ubuntu2204, { "9.0.9": `${base}-ubuntu2204-9.0.9.tgz` });
});
