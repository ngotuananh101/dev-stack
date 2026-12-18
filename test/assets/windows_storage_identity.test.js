"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");

const readSource = (file) => fs.readFileSync(path.join(__dirname, "../..", file), "utf8");

function readWindowsStorageIdentity() {
  const resource = readSource("windows/runner/Runner.rc");
  const versionInfoValue = (key) => resource.match(new RegExp(`^\\s*VALUE "${key}", "([^"]+)"`, "m"))?.[1];

  // path_provider_windows uses CompanyName and ProductName, not FileDescription.
  const company = versionInfoValue("CompanyName");
  const product = versionInfoValue("ProductName");
  assert.ok(company && product, "Expected CompanyName and ProductName in VERSIONINFO");
  return {
    supportFolder: path.win32.join(company, product),
    internalName: versionInfoValue("InternalName"),
  };
}

test("Windows product metadata selects the DevStack support folder and keeps the internal name", () => {
  assert.deepEqual(readWindowsStorageIdentity(), {
    supportFolder: "com.ponta\\DevStack",
    internalName: "dev_stack",
  });
});

test("Windows uninstall only targets the app's current support folder under AppData", () => {
  const installer = readSource("innosetup/installer.iss");
  const appDataTargets = [...installer.matchAll(/ExpandConstant\('\{%APPDATA\}\\([^']+)'\)/gi)];
  assert.deepEqual(appDataTargets.map((match) => match[1]), [readWindowsStorageIdentity().supportFolder]);
});
