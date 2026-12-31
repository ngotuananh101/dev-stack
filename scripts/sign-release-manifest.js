#!/usr/bin/env node
"use strict";

// Release manifest generator, signer and verifier for DevStack/Ponta.
//
// Trust model: every release publishes release-manifest.json, a detached
// Ed25519 signature (release-manifest.sig, base64 of the raw 64-byte
// signature over the exact manifest bytes), and release-manifest.pub.pem.
// Future clients pin the public key and verify both the signature and every
// listed asset's size and SHA-256 before using it.
//
// Private keys stay outside the repository. CI reads the key from the
// RELEASE_SIGNING_KEY secret (PEM text, base64-encoded PEM, or a file path)
// or from --private-key. Generation fails closed when no key is available.

const crypto = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");

const MANIFEST_NAME = "release-manifest.json";
const SIGNATURE_NAME = "release-manifest.sig";
const PUBLIC_KEY_NAME = "release-manifest.pub.pem";
const ARTIFACTS = new Set([MANIFEST_NAME, SIGNATURE_NAME, PUBLIC_KEY_NAME]);
const CHANNELS = new Set(["stable", "beta", "rc"]);

const ASSET_METADATA = new Map([
  ["dev-stack-windows-x64-installer.exe", { platform: "windows", format: "installer" }],
  ["dev-stack-windows-x64.zip", { platform: "windows", format: "zip" }],
  ["dev-stack-linux-x64.AppImage", { platform: "linux", format: "appimage" }],
  ["dev-stack-linux-x64.deb", { platform: "linux", format: "deb" }],
  ["dev-stack-linux-x64.rpm", { platform: "linux", format: "rpm" }],
  ["dev-stack-linux-x64.tar.gz", { platform: "linux", format: "tar.gz" }],
  ["dev-stack-linux-x64.zip", { platform: "linux", format: "zip" }],
]);

class CliError extends Error {}

function fail(message) {
  throw new CliError(message);
}

function parseArgs(argv) {
  const [command, ...rest] = argv;
  if (!command) fail("Usage: sign-release-manifest.js <generate|verify|keygen> [options]");
  const options = {};
  for (let i = 0; i < rest.length; i += 1) {
    const arg = rest[i];
    if (!arg.startsWith("--")) fail(`Unexpected argument: ${arg}`);
    const eq = arg.indexOf("=");
    if (eq >= 0) {
      options[arg.slice(2, eq)] = arg.slice(eq + 1);
      continue;
    }
    const name = arg.slice(2);
    const value = rest[i + 1];
    if (value === undefined || value.startsWith("--")) fail(`Missing value for --${name}`);
    options[name] = value;
    i += 1;
  }
  return { command, options };
}

function readPubspec(pubspecPath) {
  let content;
  try {
    content = fs.readFileSync(pubspecPath, "utf8");
  } catch (error) {
    fail(`Cannot read pubspec at ${pubspecPath}: ${error.message}`);
  }
  const match = content.match(/^version:\s*(\d+\.\d+\.\d+)(?:\+(\d+))?/m);
  if (!match) fail(`No semantic version found in ${pubspecPath}`);
  return {
    version: match[1],
    buildNumber: match[2] ? Number(match[2]) : null,
  };
}

function readPrivateKeyMaterial(raw, sourceLabel) {
  let text = raw.trim();
  if (!text) fail("Missing signing key: RELEASE_SIGNING_KEY is empty");
  if (!text.includes("-----BEGIN")) {
    try {
      if (fs.existsSync(text)) {
        text = fs.readFileSync(text, "utf8").trim();
      } else {
        const decoded = Buffer.from(text.replace(/\s+/g, ""), "base64").toString("utf8").trim();
        if (!decoded.includes("-----BEGIN")) {
          fail(`Missing signing key: cannot read ${sourceLabel} as a file or PEM/base64 key`);
        }
        text = decoded;
      }
    } catch (error) {
      if (error instanceof CliError) throw error;
      fail(`Missing signing key: cannot read ${sourceLabel}: ${error.message}`);
    }
  }
  let key;
  try {
    // GitHub secrets are often pasted with literal "\n" sequences.
    if (text.includes("\\n") && text.includes("-----BEGIN")) {
      text = text.replace(/\\n/g, "\n");
    }
    key = crypto.createPrivateKey(text);
  } catch (error) {
    fail(`Invalid signing key in ${sourceLabel}: ${error.message}`);
  }
  if (key.asymmetricKeyType !== "ed25519") {
    fail(`Signing key in ${sourceLabel} must be an Ed25519 private key`);
  }
  return key;
}

function loadSigningKey(options) {
  if (options["private-key"]) {
    const keyPath = options["private-key"];
    let raw;
    try {
      raw = fs.readFileSync(keyPath, "utf8");
    } catch (error) {
      fail(`Cannot read signing key at ${keyPath}: ${error.message}`);
    }
    return readPrivateKeyMaterial(raw, keyPath);
  }
  const secret = process.env.RELEASE_SIGNING_KEY;
  if (secret === undefined || secret.trim() === "") {
    fail("Missing signing key: set RELEASE_SIGNING_KEY or pass --private-key");
  }
  return readPrivateKeyMaterial(secret, "RELEASE_SIGNING_KEY");
}

function sha256File(filePath) {
  return crypto.createHash("sha256").update(fs.readFileSync(filePath)).digest("hex");
}

function codePointOrder(a, b) {
  if (a.name < b.name) return -1;
  if (a.name > b.name) return 1;
  return 0;
}

function buildManifest(options) {
  const { version, buildNumber } = readPubspec(options.pubspec ?? "pubspec.yaml");
  const tag = (options.tag ?? "").trim();
  if (!tag) fail("Missing --tag");
  if (tag !== `v${version}`) {
    fail(`Release tag "${tag}" does not match pubspec version "v${version}"`);
  }
  const channel = (options.channel ?? "stable").trim();
  if (!CHANNELS.has(channel)) {
    fail(`Unsupported release channel "${channel}" (expected stable, beta or rc)`);
  }
  const assetsDir = options.assets;
  if (!assetsDir) fail("Missing --assets directory");
  let entries;
  try {
    entries = fs.readdirSync(assetsDir, { withFileTypes: true });
  } catch (error) {
    fail(`Cannot read assets directory ${assetsDir}: ${error.message}`);
  }

  const assets = [];
  for (const entry of entries.sort(codePointOrder)) {
    if (ARTIFACTS.has(entry.name)) continue;
    if (!entry.isFile()) fail(`Unexpected non-file entry in release assets: ${entry.name}`);
    const metadata = ASSET_METADATA.get(entry.name);
    if (!metadata) fail(`Unsupported release asset: ${entry.name}`);
    const assetPath = path.join(assetsDir, entry.name);
    const stat = fs.statSync(assetPath);
    assets.push({
      name: entry.name,
      platform: metadata.platform,
      format: metadata.format,
      size: stat.size,
      sha256: sha256File(assetPath),
    });
  }
  if (assets.length === 0) fail(`No release assets found in ${assetsDir}`);

  let releaseNotes = options["release-notes"] ?? "";
  if (options["release-notes-file"]) {
    try {
      releaseNotes = fs.readFileSync(options["release-notes-file"], "utf8").trim();
    } catch (error) {
      fail(`Cannot read release notes file: ${error.message}`);
    }
  }

  return {
    schemaVersion: 1,
    tag,
    version,
    buildNumber,
    channel,
    releaseNotes,
    assets,
  };
}

function generate(options) {
  const outputDir = options["output-dir"];
  if (!outputDir) fail("Missing --output-dir");
  const privateKey = loadSigningKey(options);
  const publicKeyPem =
    crypto.createPublicKey(privateKey).export({ type: "spki", format: "pem" }).toString().trimEnd() + "\n";
  // The manifest deliberately carries no public key: clients must verify
  // against the key pinned in the app, not one supplied next to the release.
  const manifest = buildManifest(options);
  const manifestBytes = Buffer.from(`${JSON.stringify(manifest, null, 2)}\n`, "utf8");
  const signature = crypto.sign(null, manifestBytes, privateKey).toString("base64");

  fs.mkdirSync(outputDir, { recursive: true });
  writeAtomic(path.join(outputDir, MANIFEST_NAME), manifestBytes);
  writeAtomic(path.join(outputDir, SIGNATURE_NAME), Buffer.from(`${signature}\n`, "utf8"));
  writeAtomic(path.join(outputDir, PUBLIC_KEY_NAME), Buffer.from(publicKeyPem, "utf8"));
}

function writeAtomic(target, data) {
  const temp = `${target}.${process.pid}.tmp`;
  fs.writeFileSync(temp, data);
  fs.renameSync(temp, target);
}

function loadPublicKey(publicKeyPath) {
  let pem;
  try {
    pem = fs.readFileSync(publicKeyPath, "utf8");
  } catch (error) {
    fail(`Cannot read public key at ${publicKeyPath}: ${error.message}`);
  }
  let key;
  try {
    key = crypto.createPublicKey(pem);
  } catch (error) {
    fail(`Invalid public key at ${publicKeyPath}: ${error.message}`);
  }
  if (key.asymmetricKeyType !== "ed25519") {
    fail(`Public key at ${publicKeyPath} must be an Ed25519 public key`);
  }
  return key;
}

function verifyManifest(options) {
  if (!options.manifest) fail("Missing --manifest");
  if (!options.signature) fail("Missing --signature");
  if (!options["public-key"]) fail("Missing --public-key");
  let manifestBytes;
  let signatureText;
  try {
    manifestBytes = fs.readFileSync(options.manifest);
    signatureText = fs.readFileSync(options.signature, "utf8").trim();
  } catch (error) {
    fail(`Cannot read manifest or signature: ${error.message}`);
  }
  const publicKey = loadPublicKey(options["public-key"]);
  const signature = Buffer.from(signatureText, "base64");
  const signatureOk =
    signature.length === 64 && crypto.verify(null, manifestBytes, publicKey, signature);
  if (!signatureOk) fail("Invalid manifest signature");

  let manifest;
  try {
    manifest = JSON.parse(manifestBytes.toString("utf8"));
  } catch (error) {
    fail(`Invalid manifest JSON: ${error.message}`);
  }
  if (manifest.schemaVersion !== 1) fail(`Unsupported manifest schemaVersion: ${manifest.schemaVersion}`);
  if (typeof manifest.version !== "string" || manifest.tag !== `v${manifest.version}`) {
    fail(`Manifest tag ${String(manifest.tag)} does not match version ${String(manifest.version)}`);
  }
  if (!Array.isArray(manifest.assets) || manifest.assets.length === 0) {
    fail("Manifest contains no assets");
  }
  const seen = new Set();
  for (const asset of manifest.assets) {
    if (typeof asset.name !== "string" || asset.name !== path.basename(asset.name) || asset.name.startsWith(".")) {
      fail(`Invalid asset name in manifest: ${String(asset.name)}`);
    }
    if (seen.has(asset.name)) fail(`Duplicate asset in manifest: ${asset.name}`);
    seen.add(asset.name);
    if (!/^[0-9a-f]{64}$/.test(String(asset.sha256))) {
      fail(`Invalid SHA-256 for asset ${asset.name}`);
    }
    if (options.assets) {
      const assetPath = path.join(options.assets, asset.name);
      if (!fs.existsSync(assetPath) || !fs.statSync(assetPath).isFile()) {
        fail(`Missing asset file: ${asset.name}`);
      }
      const size = fs.statSync(assetPath).size;
      if (size !== asset.size) {
        fail(`Asset size mismatch for ${asset.name}: expected ${asset.size}, got ${size}`);
      }
      const digest = sha256File(assetPath);
      if (digest !== asset.sha256) {
        fail(`Asset SHA-256 mismatch for ${asset.name}`);
      }
    }
  }
}

function keygen(options) {
  const privatePath = options["private-key"];
  const publicPath = options["public-key"];
  if (!privatePath || !publicPath) fail("keygen requires --private-key and --public-key");
  for (const target of [privatePath, publicPath]) {
    if (fs.existsSync(target)) fail(`Refusing to overwrite existing key file: ${target}`);
  }
  const { publicKey, privateKey } = crypto.generateKeyPairSync("ed25519");
  const privatePem = privateKey.export({ type: "pkcs8", format: "pem" }).toString();
  const publicPem = publicKey.export({ type: "spki", format: "pem" }).toString();
  fs.mkdirSync(path.dirname(path.resolve(privatePath)), { recursive: true });
  fs.mkdirSync(path.dirname(path.resolve(publicPath)), { recursive: true });
  fs.writeFileSync(privatePath, privatePem, { mode: 0o600 });
  fs.writeFileSync(publicPath, publicPem);
  process.stdout.write(publicPem);
}

function main() {
  const { command, options } = parseArgs(process.argv.slice(2));
  switch (command) {
    case "generate":
      generate(options);
      break;
    case "verify":
      verifyManifest(options);
      break;
    case "keygen":
      keygen(options);
      break;
    default:
      fail(`Unknown command: ${command}`);
  }
}

try {
  main();
} catch (error) {
  if (error instanceof CliError) {
    process.stderr.write(`error: ${error.message}\n`);
    process.exit(1);
  }
  process.stderr.write(`error: ${error.stack ?? error.message}\n`);
  process.exit(1);
}
