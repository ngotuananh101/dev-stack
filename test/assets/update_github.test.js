"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const { fixtureDir, loadUpdater, plain, response } = require("./updater_test_helpers.cjs");

const asset = (name) => ({ name, browser_download_url: `https://example.test/${name}` });

for (const [platform, repo, names, expected] of [
  ["windows", "oven-sh/bun", ["bun-windows-x64-baseline.zip"], null],
  ["linux", "oven-sh/bun", ["bun-linux-x64-baseline.zip", "bun-linux-x64.zip"], "bun-linux-x64.zip"],
  ["windows", "meilisearch/meilisearch", ["win-enterprise.zip", "win-community.exe"], "win-community.exe"],
  ["windows", "example/app", ["app-arm64.msi", "app-win.txt"], "app-arm64.msi"],
  ["linux", "example/app", ["app-linux.txt", "app-x64.tar.xz"], "app-x64.tar.xz"],
  ["linux", "example/app", ["app-arm64.tar.gz"], "archive"],
  ["windows", "oven-sh/bun", [], "archive"],
  ["windows", "oven-sh/bun", null, "archive"],
]) {
  const assetsLabel = names == null ? "missing assets" : names.join(", ") || "an empty asset list";
  test(`${platform} release selection for ${repo} with ${assetsLabel}`, async (t) => {
    const u = loadUpdater(async () => response([
      { tag_name: "v1.2.3", assets: names?.map(asset) },
      { tag_name: "v1.3.0", prerelease: true, assets: [] },
    ]), fixtureDir(t));
    const fetchers = platform === "windows" ? u.fetchersWindows : u.fetchersLinux;
    const actual = await fetchers.github(repo);
    const url = expected === "archive"
      ? `https://github.com/${repo}/archive/refs/tags/v1.2.3.zip`
      : expected && asset(expected).browser_download_url;
    assert.deepEqual(plain(actual), url ? { "1.2.3": url } : {});
    const withPrereleases = await fetchers.github(repo, { includePrereleases: true });
    assert.equal(withPrereleases["1.3.0"], `https://github.com/${repo}/archive/refs/tags/v1.3.0.zip`);
  });
}
