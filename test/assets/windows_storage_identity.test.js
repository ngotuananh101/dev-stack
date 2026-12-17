"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");

test("Windows product metadata selects the new support folder without changing the internal name", () => {
  const resource = fs.readFileSync(path.join(__dirname, "../../windows/runner/Runner.rc"), "utf8");
  const versionInfoValue = (key) => resource.match(new RegExp(`^\\s*VALUE "${key}", "([^"]+)"`, "m"))?.[1];

  // path_provider_windows uses CompanyName and ProductName, not FileDescription.
  const company = versionInfoValue("CompanyName");
  const product = versionInfoValue("ProductName");
  assert.ok(company && product, "Expected CompanyName and ProductName in VERSIONINFO");
  assert.equal(path.win32.join(company, product), "com.ponta\\DevStack");
  assert.equal(versionInfoValue("InternalName"), "dev_stack");
});
