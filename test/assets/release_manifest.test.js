"use strict";

const assert = require("node:assert/strict");
const { spawnSync } = require("node:child_process");
const crypto = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");

const script = path.resolve("scripts/sign-release-manifest.js");
const { fixtureDir } = require("./updater_test_helpers.cjs");

function keyPair(t) {
  const dir = fixtureDir(t);
  const { publicKey, privateKey } = crypto.generateKeyPairSync("ed25519");
  const privatePath = path.join(dir, "release-key.pem");
  const publicPath = path.join(dir, "release-key.pub.pem");
  fs.writeFileSync(privatePath, privateKey.export({ type: "pkcs8", format: "pem" }), { mode: 0o600 });
  fs.writeFileSync(publicPath, publicKey.export({ type: "spki", format: "pem" }));
  return { dir, privatePath, publicPath, publicKey, privateKey };
}

function assets(t, files) {
  const dir = fixtureDir(t);
  for (const [name, contents] of Object.entries(files)) {
    fs.writeFileSync(path.join(dir, name), contents);
  }
  return dir;
}

function run(args, env = {}) {
  return spawnSync(process.execPath, [script, ...args], {
    encoding: "utf8",
    env: { PATH: process.env.PATH, ...env },
  });
}

function publishedVersion() {
  const pubspec = fs.readFileSync(path.resolve("pubspec.yaml"), "utf8");
  const match = pubspec.match(/^version:\s*(\d+\.\d+\.\d+)\+(\d+)/m);
  assert.ok(match, "pubspec.yaml must carry a version with build number");
  return { version: match[1], buildNumber: Number(match[2]), tag: `v${match[1]}` };
}

function generate(t, keys, assetDir, outputDir, extra = []) {
  const { tag } = publishedVersion();
  return run([
    "generate",
    "--assets", assetDir,
    "--pubspec", path.resolve("pubspec.yaml"),
    "--tag", tag,
    "--channel", "stable",
    "--release-notes", `Release notes for ${tag}`,
    "--output-dir", outputDir,
    ...extra,
  ], keys.privatePath ? { RELEASE_SIGNING_KEY: keys.privatePath } : {});
}

test("generate writes a deterministic manifest and an Ed25519 signature", (t) => {
  const keys = keyPair(t);
  const assetDir = assets(t, {
    "dev-stack-linux-x64.AppImage": "appimage-bytes",
    "dev-stack-windows-x64.zip": "windows-bytes",
  });
  const outputDir = path.join(keys.dir, "out");

  const result = generate(t, keys, assetDir, outputDir);
  assert.equal(result.status, 0, result.stderr);

  const manifestText = fs.readFileSync(path.join(outputDir, "release-manifest.json"), "utf8");
  const manifest = JSON.parse(manifestText);
  const { version, buildNumber, tag } = publishedVersion();
  assert.equal(manifest.schemaVersion, 1);
  assert.equal(manifest.tag, tag);
  assert.equal(manifest.version, version);
  assert.equal(manifest.buildNumber, buildNumber);
  assert.equal(manifest.channel, "stable");
  assert.deepEqual(manifest.releaseNotes, `Release notes for ${tag}`);
  assert.equal("publicKey" in manifest, false, "manifest must not carry a self-supplied key");
  assert.equal(manifest.assets.length, 2);

  const appImage = manifest.assets.find((asset) => asset.name === "dev-stack-linux-x64.AppImage");
  assert.equal(appImage.platform, "linux");
  assert.equal(appImage.format, "appimage");
  assert.equal(appImage.size, Buffer.byteLength("appimage-bytes"));
  assert.equal(
    appImage.sha256,
    crypto.createHash("sha256").update("appimage-bytes").digest("hex"),
  );
  const windowsZip = manifest.assets.find((asset) => asset.name === "dev-stack-windows-x64.zip");
  assert.equal(windowsZip.platform, "windows");
  assert.equal(windowsZip.format, "zip");

  const signature = fs.readFileSync(path.join(outputDir, "release-manifest.sig"), "utf8").trim();
  assert.match(signature, /^[A-Za-z0-9+/]+=*$/);
  assert.ok(
    crypto.verify(null, Buffer.from(manifestText), keys.publicKey, Buffer.from(signature, "base64")),
  );

  const again = generate(t, keys, assetDir, outputDir);
  assert.equal(again.status, 0, again.stderr);
  assert.equal(fs.readFileSync(path.join(outputDir, "release-manifest.json"), "utf8"), manifestText);
  assert.equal(fs.readFileSync(path.join(outputDir, "release-manifest.sig"), "utf8").trim(), signature);
});

test("generate accepts the private key through the signing env secret", (t) => {
  const keys = keyPair(t);
  const assetDir = assets(t, { "dev-stack-linux-x64.tar.gz": "tar-bytes" });
  const outputDir = path.join(keys.dir, "out");

  const result = generate(t, {}, assetDir, outputDir, [
    "--private-key", keys.privatePath,
  ]);
  assert.equal(result.status, 0, result.stderr);
  const manifestText = fs.readFileSync(path.join(outputDir, "release-manifest.json"), "utf8");
  const signature = fs.readFileSync(path.join(outputDir, "release-manifest.sig"), "utf8").trim();
  assert.ok(crypto.verify(null, Buffer.from(manifestText), keys.publicKey, Buffer.from(signature, "base64")));
});

test("generate fails closed when signing material is missing", (t) => {
  const keys = keyPair(t);
  const assetDir = assets(t, { "dev-stack-linux-x64.tar.gz": "tar-bytes" });
  const outputDir = path.join(keys.dir, "out");

  const result = generate(t, {}, assetDir, outputDir);
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /signing key/i);
  assert.equal(fs.existsSync(path.join(outputDir, "release-manifest.json")), false);
  assert.equal(fs.existsSync(path.join(outputDir, "release-manifest.sig")), false);
});

test("generate refuses a tag that does not match the pubspec version", (t) => {
  const keys = keyPair(t);
  const assetDir = assets(t, { "dev-stack-linux-x64.tar.gz": "tar-bytes" });
  const outputDir = path.join(keys.dir, "out");

  const result = run([
    "generate",
    "--assets", assetDir,
    "--pubspec", path.resolve("pubspec.yaml"),
    "--tag", "v9.9.9",
    "--channel", "stable",
    "--output-dir", outputDir,
  ], { RELEASE_SIGNING_KEY: keys.privatePath });
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /tag/i);
  assert.equal(fs.existsSync(path.join(outputDir, "release-manifest.json")), false);
});

test("generate refuses an empty asset directory", (t) => {
  const keys = keyPair(t);
  const assetDir = assets(t, {});
  const outputDir = path.join(keys.dir, "out");

  const result = generate(t, keys, assetDir, outputDir);
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /asset/i);
});

test("verify accepts an untampered manifest and rejects tampered signatures or assets", (t) => {
  const keys = keyPair(t);
  const assetDir = assets(t, { "dev-stack-linux-x64.AppImage": "appimage-bytes" });
  const outputDir = path.join(keys.dir, "out");
  const generated = generate(t, keys, assetDir, outputDir);
  assert.equal(generated.status, 0, generated.stderr);

  const verified = run([
    "verify",
    "--manifest", path.join(outputDir, "release-manifest.json"),
    "--signature", path.join(outputDir, "release-manifest.sig"),
    "--public-key", keys.publicPath,
    "--assets", assetDir,
  ]);
  assert.equal(verified.status, 0, verified.stderr);

  const manifestPath = path.join(outputDir, "release-manifest.json");
  const originalManifest = fs.readFileSync(manifestPath);
  const tampered = JSON.parse(originalManifest.toString());
  tampered.assets[0].sha256 = "0".repeat(64);
  fs.writeFileSync(manifestPath, `${JSON.stringify(tampered, null, 2)}\n`);
  const badSignature = run([
    "verify",
    "--manifest", manifestPath,
    "--signature", path.join(outputDir, "release-manifest.sig"),
    "--public-key", keys.publicPath,
    "--assets", assetDir,
  ]);
  assert.notEqual(badSignature.status, 0);
  assert.match(badSignature.stderr, /signature/i);
  fs.writeFileSync(manifestPath, originalManifest);

  fs.writeFileSync(path.join(assetDir, "dev-stack-linux-x64.AppImage"), "appimage-bytez");
  const badAsset = run([
    "verify",
    "--manifest", manifestPath,
    "--signature", path.join(outputDir, "release-manifest.sig"),
    "--public-key", keys.publicPath,
    "--assets", assetDir,
  ]);
  assert.notEqual(badAsset.status, 0);
  assert.match(badAsset.stderr, /SHA-256/i);
});

test("verify rejects a manifest whose tag does not match its version even when correctly signed", (t) => {
  const keys = keyPair(t);
  const assetDir = assets(t, { "dev-stack-linux-x64.AppImage": "appimage-bytes" });
  const outputDir = path.join(keys.dir, "out");
  const generated = generate(t, keys, assetDir, outputDir);
  assert.equal(generated.status, 0, generated.stderr);
  const manifestPath = path.join(outputDir, "release-manifest.json");
  const manifest = JSON.parse(fs.readFileSync(manifestPath, "utf8"));
  manifest.tag = "v9.9.9";
  const bytes = Buffer.from(`${JSON.stringify(manifest, null, 2)}\n`, "utf8");
  fs.writeFileSync(manifestPath, bytes);
  fs.writeFileSync(path.join(outputDir, "release-manifest.sig"), crypto.sign(null, bytes, keys.privateKey).toString("base64"));

  const result = run([
    "verify",
    "--manifest", manifestPath,
    "--signature", path.join(outputDir, "release-manifest.sig"),
    "--public-key", keys.publicPath,
    "--assets", assetDir,
  ]);
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /tag/i);
});

test("verify rejects a manifest signed by a different key", (t) => {
  const keys = keyPair(t);
  const otherKeys = keyPair(t);
  const assetDir = assets(t, { "dev-stack-linux-x64.AppImage": "appimage-bytes" });
  const outputDir = path.join(keys.dir, "out");
  const generated = generate(t, keys, assetDir, outputDir);
  assert.equal(generated.status, 0, generated.stderr);

  const result = run([
    "verify",
    "--manifest", path.join(outputDir, "release-manifest.json"),
    "--signature", path.join(outputDir, "release-manifest.sig"),
    "--public-key", otherKeys.publicPath,
    "--assets", assetDir,
  ]);
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /signature/i);
});

test("generate reads the signing key as inline PEM, base64 PEM or escaped PEM from the env secret", (t) => {
  const keys = keyPair(t);
  const { tag } = publishedVersion();
  const assetDir = assets(t, { "dev-stack-linux-x64.tar.gz": "tar-bytes" });
  const pem = fs.readFileSync(keys.privatePath, "utf8");
  const variants = {
    pem,
    base64: Buffer.from(pem).toString("base64"),
    escaped: pem.replace(/\n/g, "\\n"),
  };
  for (const [name, value] of Object.entries(variants)) {
    const outputDir = path.join(keys.dir, `out-${name}`);
    const result = run([
      "generate",
      "--assets", assetDir,
      "--pubspec", path.resolve("pubspec.yaml"),
      "--tag", tag,
      "--channel", "stable",
      "--output-dir", outputDir,
    ], { RELEASE_SIGNING_KEY: value });
    assert.equal(result.status, 0, `${name}: ${result.stderr}`);
    const manifestBytes = fs.readFileSync(path.join(outputDir, "release-manifest.json"));
    const signature = Buffer.from(fs.readFileSync(path.join(outputDir, "release-manifest.sig"), "utf8").trim(), "base64");
    assert.ok(crypto.verify(null, manifestBytes, keys.publicKey, signature), name);
  }
});

test("generate rejects unsupported assets and channels", (t) => {
  const keys = keyPair(t);
  const outputDir = path.join(keys.dir, "out");
  const unknownDir = assets(t, { "dev-stack-linux-x64.AppImage": "a", "notes.txt": "b" });
  const unknown = generate(t, keys, unknownDir, outputDir);
  assert.notEqual(unknown.status, 0);
  assert.match(unknown.stderr, /Unsupported release asset/i);

  const assetDir = assets(t, { "dev-stack-linux-x64.AppImage": "a" });
  const { tag } = publishedVersion();
  const badChannel = run([
    "generate",
    "--assets", assetDir,
    "--pubspec", path.resolve("pubspec.yaml"),
    "--tag", tag,
    "--channel", "nightly",
    "--output-dir", outputDir,
  ], { RELEASE_SIGNING_KEY: keys.privatePath });
  assert.notEqual(badChannel.status, 0);
  assert.match(badChannel.stderr, /channel/i);
});

test("manifest asset order does not depend on directory listing order", (t) => {
  const keys = keyPair(t);
  const outputDir = path.join(keys.dir, "out-one");
  const assetDir = assets(t, {
    "dev-stack-windows-x64.zip": "win",
    "dev-stack-linux-x64.AppImage": "linux",
    "dev-stack-linux-x64.deb": "deb",
  });
  const result = generate(t, keys, assetDir, outputDir);
  assert.equal(result.status, 0, result.stderr);
  const manifest = JSON.parse(fs.readFileSync(path.join(outputDir, "release-manifest.json"), "utf8"));
  assert.deepEqual(
    manifest.assets.map((asset) => asset.name),
    ["dev-stack-linux-x64.AppImage", "dev-stack-linux-x64.deb", "dev-stack-windows-x64.zip"],
  );
});

test("keygen creates a key pair usable for signing and refuses to overwrite it", (t) => {
  const dir = fixtureDir(t);
  const privatePath = path.join(dir, "keys", "release.pem");
  const publicPath = path.join(dir, "keys", "release.pub.pem");

  const created = run(["keygen", "--private-key", privatePath, "--public-key", publicPath]);
  assert.equal(created.status, 0, created.stderr);
  assert.equal(fs.readFileSync(publicPath, "utf8").trim(), created.stdout.trim());
  assert.equal(fs.statSync(privatePath).mode & 0o777, 0o600);

  const existing = run(["keygen", "--private-key", privatePath, "--public-key", publicPath]);
  assert.notEqual(existing.status, 0);
  assert.match(existing.stderr, /overwrite/i);
});

test("release workflow requires an explicit tag and never substitutes a date tag", () => {
  const workflow = fs.readFileSync(".github/workflows/build-assets.yml", "utf8");
  assert.doesNotMatch(workflow, /date \+'%Y\.%m\.%d-%H%M'/);
  assert.match(workflow, /RELEASE_TAG is required|release_tag is required/i);
  assert.match(workflow, /refusing to publish an unsigned release/i);
});

test("release workflow signs and publishes the manifest only with the key secret", () => {
  const workflow = fs.readFileSync(".github/workflows/build-assets.yml", "utf8");
  assert.match(workflow, /RELEASE_SIGNING_KEY:\s*\$\{\{\s*secrets\.RELEASE_SIGNING_KEY\s*\}\}/);
  assert.match(workflow, /scripts\/sign-release-manifest\.js generate/);
  assert.match(workflow, /release-manifest\.json/);
  assert.match(workflow, /release-manifest\.sig/);
  assert.match(workflow, /release-manifest\.pub\.pem/);
});
