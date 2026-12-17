"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const { fixtureDir, loadUpdater, plain, response } = require("./updater_test_helpers.cjs");

const downloadBase = "https://github.com/rustfs/rustfs/releases/download";
const api = "https://api.github.com/repos/rustfs/rustfs/releases";

function asset(tag, name, hash) {
  return { name, browser_download_url: `${downloadBase}/${tag}/${name}`, digest: hash };
}

function updater(t, releases) {
  return loadUpdater(async (url) => {
    assert.equal(url, api);
    return response(releases);
  }, fixtureDir(t));
}

function linuxCatalogEntry(u, releases) {
  const app = { id: "rustfs", exec_file: "rustfs" };
  u.applyFetchedVersions(app, releases);
  u.applyFallbackVersions(app, { apps: [{
    id: "rustfs",
    versions: {
      "1.0.0-alpha.99": `${downloadBase}/1.0.0-alpha.99/rustfs-linux-x86_64-latest.tar.gz`,
    },
  }] }, releases);
  return app;
}

test("RustFS Linux replaces the stale alpha with a versioned musl ZIP and its digest", async (t) => {
  const tag = "1.0.7";
  const hash = "b".repeat(64);
  const u = updater(t, [{ tag_name: tag, assets: [
    asset(tag, "rustfs-linux-x86_64-musl-latest.zip"),
    asset(tag, "rustfs-linux-aarch64-musl-v1.0.7.zip"),
    asset(tag, "rustfs-linux-x86_64-gnu-v1.0.7.zip", `sha256:${"a".repeat(64)}`),
    asset(tag, "rustfs-linux-x86_64-musl-v1.0.7.zip", `sha256:${hash}`),
  ] }]);

  const app = linuxCatalogEntry(u, await u.fetchersLinux.rustfs());
  assert.deepEqual(plain(app.versions), {
    "1.0.7": `${downloadBase}/1.0.7/rustfs-linux-x86_64-musl-v1.0.7.zip`,
  });
  assert.deepEqual(plain(app.sha256), { "1.0.7": hash });
});

test("RustFS Linux keeps preview support and uses the GNU ZIP when musl is absent", async (t) => {
  const tag = "v1.1.0-preview.1";
  const u = updater(t, [{ tag_name: tag, prerelease: true, assets: [
    asset(tag, "rustfs-windows-x86_64-v1.1.0-preview.1.zip"),
    asset(tag, "rustfs-linux-x86_64-gnu-v1.1.0-preview.1.zip"),
  ] }]);

  const app = linuxCatalogEntry(u, await u.fetchersLinux.rustfs());
  assert.deepEqual(plain(app.versions), {
    "1.1.0-preview.1": `${downloadBase}/v1.1.0-preview.1/rustfs-linux-x86_64-gnu-v1.1.0-preview.1.zip`,
  });
});
