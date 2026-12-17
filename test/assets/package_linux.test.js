"use strict";

const assert = require("node:assert/strict");
const { spawnSync } = require("node:child_process");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const { fixtureDir } = require("./updater_test_helpers.cjs");

function packagingFixture(t) {
  const root = fixtureDir(t);
  const bin = path.join(root, "bin");
  const tmp = path.join(root, "tmp");
  for (const dir of ["bin", "tmp", "scripts", "assets/images", "build/linux/x64/release/bundle/lib"]) {
    fs.mkdirSync(path.join(root, dir), { recursive: true });
  }
  fs.copyFileSync("scripts/package-linux.sh", path.join(root, "scripts/package-linux.sh"));
  fs.writeFileSync(path.join(root, "assets/images/icon.png"), "fixture");

  const stub = (name, body) => fs.writeFileSync(path.join(bin, name), `#!/bin/bash\n${body}\n`, { mode: 0o700 });
  // Use real filesystem utilities but never run Flutter or contact a server.
  for (const name of ["dirname", "mkdir", "tar", "gzip", "rm", "cp", "ln", "cat", "chmod", "mktemp"]) {
    fs.symlinkSync(`/usr/bin/${name}`, path.join(bin, name));
  }
  stub("dart", "exit 0");
  stub("flutter", "exit 0");
  return {
    root,
    tmp,
    stub,
    run: () => spawnSync("/bin/bash", [path.join(root, "scripts/package-linux.sh")], {
      cwd: root,
      env: { PATH: bin, TMPDIR: tmp },
      encoding: "utf8",
    }),
  };
}

test("AppImage launcher displays DevStack without changing its desktop ID", {
  skip: process.platform !== "linux",
}, (t) => {
  const { root, stub, run } = packagingFixture(t);
  stub("appimagetool", "exit 0");

  const result = run();
  assert.equal(result.status, 0, result.stderr);
  const desktopEntry = fs.readFileSync(
    path.join(root, "build/AppDir/com.ponta.dev_stack.desktop"), "utf8",
  );
  assert.match(desktopEntry, /^Name=DevStack$/m);
  assert.match(desktopEntry, /^StartupWMClass=com\.ponta\.dev_stack$/m);
});

test("AppImage packaging restricts downloads and redirects to HTTPS and cleans up after failure", {
  skip: process.platform !== "linux",
}, (t) => {
  const { root, tmp, stub, run } = packagingFixture(t);
  stub("curl", `
    printf '%s\\n' "$@" > curl-args
    while [[ $# -gt 0 ]]; do
      if [[ $1 == -o ]]; then
        case $2 in
          "$TMPDIR"/*/*) printf '%s' partial > "$2" ;;
        esac
        break
      fi
      shift
    done
    exit 22
  `);

  const result = run();
  assert.equal(result.status, 22, result.stderr);
  const args = fs.readFileSync(path.join(root, "curl-args"), "utf8").trimEnd().split("\n");
  const option = (name) => args[args.indexOf(name) + 1];
  assert.equal(args[0], "--disable", "ignore user curl configuration");
  assert.ok(args.includes("--fail"), "reject HTTP error responses");
  assert.ok(args.includes("--location"), "follow release redirects");
  assert.equal(option("--proto"), "=https");
  assert.equal(option("--proto-redir"), "=https");
  assert.equal(path.dirname(path.dirname(option("-o"))), tmp, "use a private subdirectory");
  assert.deepEqual(fs.readdirSync(tmp), [], "remove the incomplete download and its directory");
  assert.equal(fs.existsSync(path.join(root, "dist/ponta-dev-stack-linux-x64.AppImage")), false);
});
