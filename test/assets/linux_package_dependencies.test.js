"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");

const readSource = (file) => fs.readFileSync(path.join(__dirname, "../..", file), "utf8");

function workflowStep(workflow, name, nextName) {
  const start = workflow.indexOf(`      - name: ${name}`);
  assert.ok(start >= 0, `Expected workflow step "${name}"`);
  const end = workflow.indexOf(`      - name: ${nextName}`, start);
  assert.ok(end > start, `Expected workflow step "${nextName}" after "${name}"`);
  return workflow.slice(start, end);
}

function declaredDepends(step) {
  return [...step.matchAll(/--depends\s+("[^"]+"|\S+)/g)]
    .map((match) => match[1].replace(/^"|"$/g, ""));
}

test("Linux packages depend only on the GTK runtime the bundle links", () => {
  const workflow = readSource(".github/workflows/build-assets.yml");

  const deb = workflowStep(workflow, "Package Linux .deb (via fpm)", "Upload Linux .deb");
  assert.deepEqual(declaredDepends(deb), ["libgtk-3-0 | libgtk-3-0t64"]);

  const rpm = workflowStep(workflow, "Package Linux .rpm (via fpm)", "Upload Linux .rpm");
  assert.deepEqual(declaredDepends(rpm), ["gtk3"]);
});

test("Linux build jobs do not install the removed AppIndicator development package", () => {
  for (const file of [".github/workflows/verify.yml", ".github/workflows/build-assets.yml"]) {
    assert.doesNotMatch(readSource(file), /libayatana-appindicator3-dev/);
  }
});

test("Local AppImage packaging does not bundle unused AppIndicator libraries", () => {
  assert.doesNotMatch(readSource("scripts/package-linux.sh"), /ayatana|dbusmenu/i);
});
