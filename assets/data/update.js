const fs = require("node:fs").promises;
const path = require("node:path");

/**
 * Hàm hỗ trợ sắp xếp các chuỗi phiên bản theo thứ tự giảm dần (Semantic Versioning)
 */
function sortVersions(versions) {
  if (!Array.isArray(versions)) return [];
  return [...new Set(versions)].sort((a, b) => {
    const partsA = String(a)
      .split(".")
      .map((v) => Number.parseInt(v, 10) || 0);
    const partsB = String(b)
      .split(".")
      .map((v) => Number.parseInt(v, 10) || 0);
    for (let i = 0; i < Math.max(partsA.length, partsB.length); i++) {
      const numA = partsA[i] || 0;
      const numB = partsB[i] || 0;
      if (numA > numB) return -1;
      if (numA < numB) return 1;
    }
    return 0;
  });
}

/**
 * Lọc lấy phiên bản Patch mới nhất cho mỗi cụm Major.Minor và sắp xếp giảm dần
 */
function sortVersionsObject(versionsObj) {
  if (!versionsObj || typeof versionsObj !== "object") return {};
  const allKeys = Object.keys(versionsObj);
  if (allKeys.length === 0) return {};

  const sortedKeys = sortVersions(allKeys);
  const latestPatchVersions = {};

  sortedKeys.forEach((v) => {
    const parts = v.split(".");
    const key = parts.length >= 2 ? `${parts[0]}.${parts[1]}` : v;
    if (!latestPatchVersions[key]) latestPatchVersions[key] = v;
  });

  const result = {};
  sortVersions(Object.values(latestPatchVersions)).forEach((k) => {
    result[k] = versionsObj[k];
  });
  return result;
}

/**
 * Helper fetch danh sách bản phát hành MariaDB theo matcher tệp
 */
async function fetchMariadbReleases(fileMatcher) {
  const res = await fetch("https://downloads.mariadb.org/rest-api/mariadb/");
  const data = await res.json();
  const versions = {};
  if (!data.major_releases) return versions;

  for (const r of data.major_releases) {
    if (r.release_status === "Preview") continue;
    const majorRes = await fetch(
      `https://downloads.mariadb.org/rest-api/mariadb/${r.release_id}`,
    );
    const majorData = await majorRes.json();
    if (!majorData.releases) continue;

    for (const [releaseVer, details] of Object.entries(majorData.releases)) {
      const match = details.files?.find((file) => fileMatcher(file, releaseVer));
      if (match?.file_download_url) {
        versions[releaseVer] = match.file_download_url.replace(
          /^http:\/\//,
          "https://",
        );
      }
    }
  }
  return versions;
}

const STABLE_VERSION = /^\d+\.\d+\.\d+$/;
const MONGODB_LINUX_TARGETS = ["ubuntu2004", "ubuntu2204", "ubuntu2404", "debian12"];
const MONGODB_LINUX_ARCHIVES = "https://fastdl.mongodb.org/linux/mongodb-linux-x86_64";

async function fetchNodejsReleases({ minMajor, archive, urlBuilder }) {
  const res = await fetch("https://nodejs.org/download/release/index.json");
  const data = await res.json();
  const versions = {};
  const ltsLabels = {};
  for (const release of data) {
    const version = release.version?.replace(/^v/, "");
    if (!STABLE_VERSION.test(version) ||
        Number.parseInt(version, 10) < minMajor ||
        !release.files?.includes(archive)) continue;
    versions[version] = urlBuilder(version);
    if (release.lts) {
      ltsLabels[version] = typeof release.lts === "string" ? release.lts : "LTS";
    }
  }
  return { versions, ltsLabels };
}

/**
 * Helper fetch danh sách bản phát hành MySQL từ Docker Hub tags theo urlBuilder
 */
async function fetchMysqlReleases(urlBuilder) {
  const regex = /^(\d+\.\d+\.\d+)$/;
  const versions = {};
  for (let p = 1; p <= 3; p++) {
    const res = await fetch(
      `https://hub.docker.com/v2/namespaces/library/repositories/mysql/tags?page=${p}&page_size=100`,
    );
    const data = await res.json();
    data.results?.forEach((t) => {
      if (regex.test(t.name)) {
        const majorMinor = t.name.split(".").slice(0, 2).join(".");
        versions[t.name] = urlBuilder(t.name, majorMinor);
      }
    });
  }
  return versions;
}

/**
 * Helper fetch danh sách bản phát hành Elasticsearch từ GitHub tags theo urlBuilder
 */
async function fetchElasticsearchReleases(urlBuilder) {
  const res = await fetch(
    "https://api.github.com/repos/elastic/elasticsearch/tags",
    {
      headers: {
        Accept: "application/vnd.github.v3+json",
        "User-Agent": "Ponta-Update",
      },
    },
  );
  const data = await res.json();
  const versions = {};
  if (!Array.isArray(data)) return {};

  data.forEach((t) => {
    const ver = t.name.replace(/^v/i, "");
    const parts = ver.split(".").map(Number);
    if (parts[0] >= 8) {
      versions[ver] = urlBuilder(ver);
    }
  });
  return versions;
}

const GITHUB_EXACT_ASSETS = {
  windows: {
    "mongodb-js/compass": (a) =>
      a.name.toLowerCase().includes("win32-x64") &&
      a.name.toLowerCase().endsWith(".zip") &&
      !a.name.toLowerCase().includes("isolated") &&
      !a.name.toLowerCase().includes("readonly"),
    "HeidiSQL/HeidiSQL": (a) =>
      a.name.toLowerCase().endsWith("_64_portable.zip"),
    "oven-sh/bun": (a) => a.name === "bun-windows-x64.zip",
    "denoland/deno": (a) =>
      a.name.toLowerCase().includes("x86_64-pc-windows-msvc") &&
      a.name.toLowerCase().endsWith(".zip"),
  },
  linux: {
    "oven-sh/bun": (a) => a.name === "bun-linux-x64.zip",
    "denoland/deno": (a) =>
      a.name.toLowerCase().includes("x86_64-unknown-linux-gnu") &&
      a.name.toLowerCase().endsWith(".zip"),
  },
};

function isWindowsReleaseAsset(name) {
  return name.endsWith(".zip") || name.endsWith(".msi") || name.endsWith(".exe");
}

function selectWindowsReleaseAsset(assets, repoPath) {
  return assets.find(({ name }) => {
    const lower = name.toLowerCase();
    return (lower.includes("win") || lower.includes("x64")) &&
      isWindowsReleaseAsset(lower) &&
      (repoPath !== "meilisearch/meilisearch" || !lower.includes("enterprise"));
  }) || assets.find(({ name }) => isWindowsReleaseAsset(name.toLowerCase()));
}

function selectLinuxReleaseAsset(assets) {
  return assets.find(({ name }) => {
    const lower = name.toLowerCase();
    return (lower.includes("linux") || lower.includes("x64")) &&
      (lower.endsWith(".tar.gz") || lower.endsWith(".tar.xz") || lower.endsWith(".zip"));
  });
}

function githubReleaseUrl(release, repoPath, platform, exactMatcher) {
  const archive = `https://github.com/${repoPath}/archive/refs/tags/${release.tag_name}.zip`;
  const { assets } = release;
  if (assets?.length > 0) {
    if (exactMatcher) return assets.find(exactMatcher)?.browser_download_url;
    let asset;
    if (platform === "windows") asset = selectWindowsReleaseAsset(assets, repoPath);
    if (platform === "linux") asset = selectLinuxReleaseAsset(assets);
    if (asset) return asset.browser_download_url;
  }
  return archive;
}

/**
 * Helper fetch danh sách bản phát hành từ GitHub Releases theo nền tảng
 */
async function fetchGithubReleases({ repoPath, platform, options = {} }) {
  const res = await fetch(
    `https://api.github.com/repos/${repoPath}/releases`,
    {
      headers: {
        Accept: "application/vnd.github.v3+json",
        "User-Agent": "Ponta-Update",
      },
    },
  );
  const data = await res.json();
  const versions = {};
  if (!Array.isArray(data)) return {};

  const exactMatcher = GITHUB_EXACT_ASSETS[platform]?.[repoPath];

  data.forEach((r) => {
    if (r.prerelease && !options.includePrereleases) return;
    const ver = r.tag_name.replace(
      /^(bun-v|v|release-|redis-|redis|r(?=\d))/i,
      "",
    );
    const url = githubReleaseUrl(r, repoPath, platform, exactMatcher);
    if (url) versions[ver] = url;
  });
  return versions;
}

function compassLinuxUrl(version) {
  return `https://github.com/mongodb-js/compass/releases/download/v${version}/mongodb-compass-${version}-linux-x64.tar.gz`;
}

// Only call the fixed Compass API endpoint and never forward a token on redirects.
const COMPASS_RELEASES_API = 'https://api.github.com/repos/mongodb-js/compass/releases';

function compassRequestOptions() {
  return { headers: githubReleaseHeaders(), redirect: 'error' };
}

async function fetchCompassReleaseAssets(release) {
  if (!Number.isSafeInteger(release.id) || release.id <= 0) {
    throw new Error('Malformed Compass release identity');
  }
  const assets = [];
  let page = 1;
  while (true) {
    const res = await fetch(
      `${COMPASS_RELEASES_API}/${release.id}/assets?per_page=100&page=${page}`,
      compassRequestOptions(),
    );
    if (!res.ok) {
      throw new Error(`Compass release assets request failed: ${res.status}`);
    }
    const pageAssets = await res.json();
    if (!Array.isArray(pageAssets)) {
      throw new TypeError('Malformed Compass release assets');
    }
    assets.push(...pageAssets);
    if (!res.headers.get('link')?.includes('rel="next"')) break;
    page++;
  }
  return assets;
}

async function fetchCompassLinuxBundle(release) {
  if (release.draft || release.prerelease) return null;
  const match = /^v(\d+\.\d+\.\d+)$/.exec(release.tag_name ?? "");
  if (!match) return null;

  const version = match[1];
  const name = `mongodb-compass-${version}-linux-x64.tar.gz`;
  const url = compassLinuxUrl(version);
  const assets = await fetchCompassReleaseAssets(release);
  const asset = assets.find((a) => a.name === name && a.browser_download_url === url);
  const digest = /^sha256:([a-f0-9]{64})$/i.exec(asset?.digest ?? "");
  return digest ? { version, url, hash: digest[1].toLowerCase() } : null;
}

async function fetchCompassLinuxReleases() {
  const versions = {};
  const sha256 = {};
  let page = 1;
  while (true) {
    const res = await fetch(
      `${COMPASS_RELEASES_API}?per_page=100&page=${page}`,
      compassRequestOptions(),
    );
    if (!res.ok) throw new Error(`Compass releases request failed: ${res.status}`);
    const releases = await res.json();
    if (!Array.isArray(releases)) throw new Error("Malformed Compass release index");
    for (const release of releases) {
      const bundle = await fetchCompassLinuxBundle(release);
      if (!bundle) continue;
      versions[bundle.version] = bundle.url;
      sha256[bundle.version] = bundle.hash;
    }
    if (!res.headers.get("link")?.includes('rel="next"')) break;
    page++;
  }
  return { versions, sha256 };
}

// === CÁC HÀM FETCH DỮ LIỆU WINDOWS ===

/**
 * Helper lấy danh sách Go stable từ go.dev, kèm checksum chính thức.
 * `include=all` trả về cả bản unstable; chỉ giữ bản stable và cắt xuống
 * patch mới nhất của mỗi minor.
 */
async function fetchGoReleases(os) {
  const res = await fetch("https://go.dev/dl/?mode=json&include=all");
  const data = await res.json();
  if (!Array.isArray(data)) throw new Error("Malformed Go release index");

  const versions = {};
  const sha256 = {};
  for (const release of data) {
    if (!release?.stable) continue;
    const file = release.files?.find(
      (f) => f.kind === "archive" && f.os === os && f.arch === "amd64",
    );
    if (!file?.filename || !/^[a-f0-9]{64}$/i.test(file.sha256 ?? "")) continue;
    const version = String(release.version).replace(/^go/, "");
    versions[version] = `https://go.dev/dl/${file.filename}`;
    sha256[version] = file.sha256.toLowerCase();
  }
  return { versions, sha256 };
}

/**
 * Helper lấy danh sách Flutter stable từ flutter_infra_release, kèm checksum.
 * Chỉ nhận version dạng `x.y.z` (các bản Flutter 1.x đời đầu không dùng được
 * làm SDK hiện tại) và giữ patch mới nhất của mỗi minor.
 */
async function fetchFlutterReleases(os) {
  const file = os === "windows" ? "releases_windows.json" : "releases_linux.json";
  const res = await fetch(
    `https://storage.googleapis.com/flutter_infra_release/releases/${file}`,
  );
  const data = await res.json();
  if (!Array.isArray(data?.releases) || typeof data.base_url !== "string") {
    throw new TypeError("Malformed Flutter release index");
  }

  let baseEnd = data.base_url.length;
  while (baseEnd > 0 && data.base_url[baseEnd - 1] === "/") baseEnd--;
  if (baseEnd === 0) throw new Error("Malformed Flutter release index");
  const baseUrl = data.base_url.slice(0, baseEnd);
  const versions = {};
  const sha256 = {};
  for (const release of data.releases) {
    if (release?.channel !== "stable" || !/^\d+\.\d+\.\d+$/.test(release.version ?? "")) continue;
    if (!release.archive || !/^[a-f0-9]{64}$/i.test(release.sha256 ?? "")) continue;
    versions[release.version] = `${baseUrl}/${release.archive}`;
    sha256[release.version] = release.sha256.toLowerCase();
  }
  return { versions, sha256 };
}

/**
 * Chuyển tên bản phát hành của Adoptium thành khoá version của catalog.
 *
 * Hai dạng tồn tại: `jdk8u512-b09` (JDK 8 chưa dùng version có dấu chấm) và
 * `jdk-21.0.13+9`. Không dùng `version_data.semver` vì trường đó bị lệch với
 * bản thật ở các JDK mới: JDK 27 báo `27.0.1` trong khi gói là `27.0.1.0.2`.
 */
function javaVersionFromReleaseName(releaseName) {
  const name = String(releaseName ?? "").trim();
  const legacy = /^jdk(\d+)u(\d+)(?:-b\d+)?$/i.exec(name);
  if (legacy) return `${legacy[1]}.0.${legacy[2]}`;
  const dotted = /^jdk-(\d+(?:\.\d+)*)(?:\+\d+)?$/i.exec(name);
  if (dotted) return dotted[1];
  return null;
}

/**
 * Chọn những feature version còn dùng được: toàn bộ bản LTS cộng với các bản
 * feature từ LTS mới nhất trở đi. Các bản trung gian đã hết hỗ trợ (16, 18–24)
 * chỉ làm dài danh sách mà không ai cài.
 */
function javaFeatureVersions(index) {
  const lts = (index?.available_lts_releases ?? [])
    .map((n) => Number.parseInt(n, 10))
    .filter(Number.isFinite);
  const newestLts = Number.parseInt(index?.most_recent_lts, 10) || Math.max(0, ...lts);
  const current = (index?.available_releases ?? [])
    .map((n) => Number.parseInt(n, 10))
    .filter((n) => Number.isFinite(n) && n >= newestLts);
  return [...new Set([...lts, ...current])].sort((a, b) => b - a);
}

/**
 * Helper lấy JDK (Temurin) từ API của Eclipse Adoptium.
 *
 * Adoptium không có một release index duy nhất: phải hỏi danh sách feature
 * version rồi hỏi bản GA mới nhất của từng version. Chỉ lấy gói `jdk` (không
 * phải `jre`) cho `x64` đúng hệ điều hành, kèm SHA-256 do Adoptium công bố.
 */
async function fetchJavaReleases(os) {
  const indexRes = await fetch("https://api.adoptium.net/v3/info/available_releases");
  const index = await indexRes.json();
  if (!Array.isArray(index?.available_releases) || !Array.isArray(index?.available_lts_releases)) {
    throw new TypeError("Malformed Adoptium release index");
  }

  const versions = {};
  const sha256 = {};
  for (const feature of javaFeatureVersions(index)) {
    const res = await fetch(
      `https://api.adoptium.net/v3/assets/latest/${feature}/hotspot?architecture=x64&image_type=jdk&os=${os}&vendor=eclipse`,
    );
    const assets = await res.json();
    if (!Array.isArray(assets)) throw new Error(`Malformed Adoptium assets for Java ${feature}`);

    const binary = assets.find(
      (asset) =>
        asset?.binary?.image_type === "jdk" &&
        asset?.binary?.jvm_impl === "hotspot" &&
        asset?.binary?.architecture === "x64" &&
        asset?.binary?.os === os &&
        typeof asset?.binary?.package?.link === "string",
    );
    if (!binary) continue;

    const version = javaVersionFromReleaseName(binary.release_name);
    const checksum = binary.binary.package.checksum;
    if (!version || !/^[a-f0-9]{64}$/i.test(checksum ?? "")) continue;

    versions[version] = binary.binary.package.link;
    sha256[version] = checksum.toLowerCase();
  }
  return { versions, sha256 };
}

/**
 * Sắp xếp và cắt xuống patch mới nhất mỗi minor, giữ nguyên checksum của
 * những version còn lại.
 */
function selectLatestPatches(result) {
  const versions = sortVersionsObject(result.versions ?? {});
  const sha256 = {};
  for (const version of Object.keys(versions)) {
    if (result.sha256?.[version]) sha256[version] = result.sha256[version];
  }
  return { versions, sha256 };
}

const fetchersWindows = {
  nodejs() {
    return fetchNodejsReleases({
      minMajor: 4,
      archive: "win-x64-zip",
      urlBuilder: (ver) =>
        `https://nodejs.org/dist/v${ver}/node-v${ver}-win-x64.zip`,
    });
  },

  async go() {
    return selectLatestPatches(await fetchGoReleases("windows"));
  },

  async flutter() {
    return selectLatestPatches(await fetchFlutterReleases("windows"));
  },

  async java() {
    return selectLatestPatches(await fetchJavaReleases("windows"));
  },

  async php(prefix) {
    const baseUrl = "https://downloads.php.net/~windows/releases/archives/";
    const res = await fetch(baseUrl);
    const html = await res.text();
    const versions = {};
    const regex = new RegExp(
      String.raw`php-(${prefix}\.\d+)-nts-Win32-.*?-x64\.zip`,
      "gi",
    );
    const matches = html.matchAll(regex);
    for (const match of matches) {
      versions[match[1]] = baseUrl + match[0];
    }
    return versions;
  },

  mysql() {
    return fetchMysqlReleases(
      (name, majorMinor) =>
        `https://cdn.mysql.com/Downloads/MySQL-${majorMinor}/mysql-${name}-winx64.zip`,
    );
  },

  mariadb() {
    return fetchMariadbReleases((f) => f.file_name?.endsWith("-winx64.zip"));
  },

  async mongodb() {
    const res = await fetch("https://downloads.mongodb.org/current.json");
    const json = await res.json();
    const versions = {};
    json.versions?.forEach((v) => {
      if (v.version.match(/-(rc|alpha|beta)/i)) return;
      const win = v.downloads?.find(
        (d) =>
          d.target === "windows" && d.arch === "x86_64" && d.edition === "base",
      );
      if (win?.archive) versions[v.version] = win.archive.url;
    });
    return versions;
  },

  async postgresql() {
    const res = await fetch(
      "https://www.enterprisedb.com/download-postgresql-binaries",
    );
    const html = await res.text();
    const versions = {};
    const versionRegex =
      /Version\s*<!--\s*-->([\d.]+)(?:<span[^>]*>.*?<\/span>)?<\/span>[\s\S]*?<a\s+href="([^"]+)"[^>]*>\s*<img\s+alt="Windows x86-64"/gi;
    const matches = html.matchAll(versionRegex);

    for (const match of matches) {
      const version = match[1];
      let url = match[2];
      if (
        html.substring(match.index, match.index + 500).includes("Not supported")
      ) {
        continue;
      }
      if (url.startsWith("/") || !url.startsWith("http")) {
        url = "https://www.enterprisedb.com" + url;
      }
      versions[version] = url;
    }
    return versions;
  },

  async apache() {
    const res = await fetch("https://www.apachelounge.com/download/");
    const html = await res.text();
    const regex =
      /href="([^"]*?\/binaries\/httpd-([\d.]+)-\d+-win64-.*?\.zip)"/gi;
    const versions = {};
    for (const m of html.matchAll(regex)) {
      versions[m[2]] = m[1].startsWith("http")
        ? m[1]
        : `https://www.apachelounge.com${m[1]}`;
    }
    return versions;
  },

  github(repoPath, options = {}) {
    return fetchGithubReleases({
      repoPath,
      platform: "windows",
      options,
    });
  },

  elasticsearch() {
    return fetchElasticsearchReleases(
      (ver) =>
        `https://artifacts.elastic.co/downloads/elasticsearch/elasticsearch-${ver}-windows-x86_64.zip`,
    );
  },
};

const BUILDER_REPO = "ngotuananh101/devstack-app-builder";
const BUILDER_API_ORIGIN = "https://api.github.com";
const BUILDER_RELEASES_PATH = `/repos/${BUILDER_REPO}/releases`;
// Every builder-produced runtime is musl-based: musl-dynamic for the ones that
// link libc, static musl for Redis. No other target is accepted.
const BUILDER_BUNDLES = [
  { runtime: "php", pattern: /^php-(\d+\.\d+\.\d+)-musl-dynamic-x86_64-([a-f0-9]{16})\.tar\.gz$/ },
  { runtime: "apache", pattern: /^apache-(\d+\.\d+\.\d+)-musl-dynamic-x86_64-([a-f0-9]{16})\.tar\.gz$/ },
  // PostgreSQL has used two-part versions since v10 (18.6, 17.11).
  { runtime: "postgresql", pattern: /^postgresql-(\d+(?:\.\d+)+)-musl-dynamic-x86_64-([a-f0-9]{16})\.tar\.gz$/ },
  { runtime: "redis", pattern: /^redis-(\d+\.\d+\.\d+)-musl-x86_64-([a-f0-9]{16})\.tar\.gz$/ },
];
let builderReleaseIndex;

function builderBundleVersion(url, assetPattern, expectedAssetName = null) {
  try {
    const parsed = new URL(url);
    if (
      parsed.protocol !== "https:" || parsed.hostname !== "github.com" ||
      parsed.username || parsed.password || parsed.port || parsed.search || parsed.hash ||
      !parsed.pathname.startsWith(`/${BUILDER_REPO}/releases/download/`)
    ) return null;
    const assetName = path.posix.basename(parsed.pathname);
    if (expectedAssetName != null && assetName !== expectedAssetName) return null;
    return assetPattern.exec(assetName)?.[1] ?? null;
  } catch (_) {
    return null;
  }
}

function builderLinkIsValid(url, pathPattern) {
  try {
    const parsed = new URL(url);
    return parsed.origin === BUILDER_API_ORIGIN && !parsed.username &&
      !parsed.password && !parsed.port && !parsed.hash &&
      pathPattern.test(parsed.pathname);
  } catch (_) {
    return false;
  }
}

// Never follow a server-supplied link off the builder API: only this
// repository's release and release-asset pathnames are acceptable targets.
const BUILDER_RELEASE_PATH = new RegExp(`^${BUILDER_RELEASES_PATH}$`);

function builderNextLink(headers) {
  const link = headers.get("link");
  // Exclude both delimiters from the target so a failed match cannot
  // rescan it from another opening bracket.
  return link == null ? null : /<([^<>]+)>[ \t]*;[ \t]*rel="next"/.exec(link)?.[1] ?? null;
}

function githubReleaseHeaders() {
  return {
    Accept: "application/vnd.github+json",
    "User-Agent": "Ponta-Update",
    ...(process.env.GITHUB_TOKEN ? { Authorization: `Bearer ${process.env.GITHUB_TOKEN}` } : {}),
  };
}

function isStableBuilderRelease(release) {
  if (!release || typeof release !== "object") {
    throw new Error("Malformed builder release entry");
  }
  if (release.draft || release.prerelease) return false;
  if (!Number.isSafeInteger(release.id) || release.id <= 0) {
    throw new Error("Malformed builder release identity");
  }
  return true;
}

async function fetchBuilderReleasePages() {
  const releases = [];
  let url = `${BUILDER_API_ORIGIN}${BUILDER_RELEASES_PATH}?per_page=100&page=1`;
  const visited = new Set();
  while (url) {
    if (visited.has(url)) throw new Error("Repeated builder release pagination link");
    if (!builderLinkIsValid(url, BUILDER_RELEASE_PATH)) {
      throw new Error("Invalid builder release pagination link");
    }
    visited.add(url);
    const res = await fetch(url, { headers: githubReleaseHeaders() });
    if (!res.ok) throw new Error(`Builder release index returned HTTP ${res.status}`);
    const page = await res.json();
    if (!Array.isArray(page)) throw new Error("Malformed builder release index");
    for (const release of page) {
      if (isStableBuilderRelease(release)) releases.push(release);
    }
    url = builderNextLink(res.headers);
  }
  return releases;
}

// A release's embedded asset list can be truncated, so every stable release is
// scanned through its own paginated assets endpoint.
async function fetchBuilderReleaseAssets(releaseId) {
  const pathname = `${BUILDER_RELEASES_PATH}/${releaseId}/assets`;
  const pattern = new RegExp(`^${pathname}$`);
  const assets = [];
  let url = `${BUILDER_API_ORIGIN}${pathname}?per_page=100&page=1`;
  const visited = new Set();
  while (url) {
    if (visited.has(url)) throw new Error("Repeated builder asset pagination link");
    if (!builderLinkIsValid(url, pattern)) {
      throw new Error("Invalid builder asset pagination link");
    }
    visited.add(url);
    const res = await fetch(url, { headers: githubReleaseHeaders() });
    if (!res.ok) throw new Error(`Builder asset index returned HTTP ${res.status}`);
    const page = await res.json();
    if (!Array.isArray(page)) throw new Error("Malformed builder asset index");
    for (const asset of page) {
      if (!asset || typeof asset !== "object") {
        throw new Error("Malformed builder asset entry");
      }
      assets.push(asset);
    }
    url = builderNextLink(res.headers);
  }
  return assets;
}

function recordBuilderAsset(index, asset) {
  for (const { runtime, pattern } of BUILDER_BUNDLES) {
    const match = pattern.exec(asset.name ?? "");
    // The URL basename must name the exact bundle claimed by `name`.
    if (!match || builderBundleVersion(asset.browser_download_url, pattern, asset.name) !== match[1]) continue;
    const version = match[1];
    const runtimeIndex = index[runtime];
    // GitHub returns newest releases first; never replace a newer build.
    if (runtimeIndex.versions[version]) continue;
    runtimeIndex.versions[version] = asset.browser_download_url;
    const digest = /^sha256:([a-f0-9]{64})$/i.exec(asset.digest ?? "");
    if (digest) runtimeIndex.sha256[version] = digest[1].toLowerCase();
    return;
  }
}

// One complete, historical scan shared by every PHP minor and by Redis.
async function fetchBuilderReleaseIndex() {
  const index = Object.fromEntries(
    BUILDER_BUNDLES.map(({ runtime }) => [runtime, { versions: {}, sha256: {} }]),
  );
  const releases = await fetchBuilderReleasePages();
  for (const release of releases) {
    const assets = await fetchBuilderReleaseAssets(release.id);
    for (const asset of assets) recordBuilderAsset(index, asset);
  }
  return index;
}

function builderRuntimeIndex(runtime) {
  builderReleaseIndex ??= fetchBuilderReleaseIndex();
  return builderReleaseIndex.then((index) => index[runtime]);
}

function selectBuilderRuntime(runtimeIndex, accept) {
  const versions = Object.fromEntries(
    sortVersions(Object.keys(runtimeIndex.versions))
      .filter((version) => accept(version))
      .map((version) => [version, runtimeIndex.versions[version]]),
  );
  const sha256 = Object.fromEntries(
    Object.keys(versions).filter((version) => runtimeIndex.sha256[version])
      .map((version) => [version, runtimeIndex.sha256[version]]),
  );
  return { versions, sha256 };
}

// === CÁC HÀM FETCH DỮ LIỆU LINUX ===

const fetchersLinux = {
  // Portable-builder runtimes abort the whole run on a discovery failure; every
  // other runtime keeps the previous best-effort behavior.
  isBuilderBacked: (app) =>
    ["php", "apache", "postgresql", "redis"].includes(portableBundleRuntime(app)),
  async php(prefix) {
    return selectBuilderRuntime(await builderRuntimeIndex("php"), (version) =>
      version.startsWith(`${prefix}.`),
    );
  },
  async apache() {
    return selectBuilderRuntime(await builderRuntimeIndex("apache"), () => true);
  },
  async postgresql() {
    return selectBuilderRuntime(await builderRuntimeIndex("postgresql"), () => true);
  },
  async redis() {
    return selectBuilderRuntime(await builderRuntimeIndex("redis"), () => true);
  },
  "mongodb-compass": fetchCompassLinuxReleases,
  nodejs() {
    return fetchNodejsReleases({
      minMajor: 18,
      archive: "linux-x64",
      urlBuilder: (ver) =>
        `https://nodejs.org/dist/v${ver}/node-v${ver}-linux-x64.tar.gz`,
    });
  },

  async go() {
    return selectLatestPatches(await fetchGoReleases("linux"));
  },

  async flutter() {
    return selectLatestPatches(await fetchFlutterReleases("linux"));
  },

  async java() {
    return selectLatestPatches(await fetchJavaReleases("linux"));
  },

  async caddy() {
    const res = await fetch(
      "https://api.github.com/repos/caddyserver/caddy/releases",
      {
        headers: {
          Accept: "application/vnd.github.v3+json",
          "User-Agent": "Ponta-Update",
        },
      },
    );
    const data = await res.json();
    const versions = {};
    if (!Array.isArray(data)) return {};
    data.forEach((r) => {
      if (r.prerelease) return;
      const ver = r.tag_name.replace(/^v/i, "");
      const asset = r.assets?.find(
        (a) =>
          a.name.includes("linux_amd64.tar.gz") ||
          a.name.includes("linux_x86_64.tar.gz"),
      );
      if (asset) {
        versions[ver] = asset.browser_download_url;
      }
    });
    return versions;
  },

  async nginx() {
    // Static Nginx binaries for Linux from Jakub Jirutka (Alpine/musl static builds)
    const res = await fetch("https://jirutka.github.io/nginx-binaries/index.json");
    const data = await res.json();
    const versions = {};
    if (data && Array.isArray(data.contents)) {
      data.contents
        .filter(
          (item) =>
            item.os === "linux" &&
            item.arch === "x86_64" &&
            item.name === "nginx" &&
            !item.variant,
        )
        .forEach((item) => {
          versions[item.version] =
            `https://jirutka.github.io/nginx-binaries/${item.filename}`;
        });
    }
    return versions;
  },

  mysql() {
    return fetchMysqlReleases(
      (name, majorMinor) =>
        `https://cdn.mysql.com/Downloads/MySQL-${majorMinor}/mysql-${name}-linux-glibc2.28-x86_64.tar.xz`,
    );
  },

  mariadb() {
    return fetchMariadbReleases(
      (file, version) =>
        file.file_name === `mariadb-${version}-linux-systemd-x86_64.tar.gz` ||
        file.file_name === `mariadb-${version}-linux-x86_64.tar.gz`,
    );
  },

  async mongodb() {
    const res = await fetch("https://downloads.mongodb.org/current.json");
    const json = await res.json();
    const versions = {};
    const byDistro = {};
    for (const { version, downloads = [] } of json.versions ?? []) {
      if (!STABLE_VERSION.test(version)) continue;
      const availableTargets = new Set();
      for (const { target, arch, edition, archive } of downloads) {
        if (!MONGODB_LINUX_TARGETS.includes(target) || arch !== "x86_64" ||
            (edition !== "base" && edition !== "targeted") ||
            archive?.url !== `${MONGODB_LINUX_ARCHIVES}-${target}-${version}.tgz`) continue;
        (byDistro[target] ??= {})[version] = archive.url;
        availableTargets.add(target);
      }
      // Older clients substitute any supported target into this template.
      if (availableTargets.size === MONGODB_LINUX_TARGETS.length) {
        versions[version] = `${MONGODB_LINUX_ARCHIVES}-{mongo_distro}-${version}.tgz`;
      }
    }
    if (Object.keys(byDistro).length === 0) return null;
    return { versions, byDistro };
  },

  async meilisearch() {
    const res = await fetch(
      "https://api.github.com/repos/meilisearch/meilisearch/releases",
      {
        headers: {
          Accept: "application/vnd.github.v3+json",
          "User-Agent": "Ponta-Update",
        },
      },
    );
    const data = await res.json();
    const versions = {};
    if (!Array.isArray(data)) return {};
    data.forEach((r) => {
      if (r.prerelease) return;
      const ver = r.tag_name.replace(/^v/i, "");
      const asset = r.assets?.find(
        (a) => a.name === "meilisearch-linux-amd64",
      );
      if (asset) {
        versions[ver] = asset.browser_download_url;
      }
    });
    return versions;
  },

  async rustfs() {
    const res = await fetch(
      "https://api.github.com/repos/rustfs/rustfs/releases",
      {
        headers: {
          Accept: "application/vnd.github.v3+json",
          "User-Agent": "Ponta-Update",
        },
      },
    );
    const data = await res.json();
    const versions = {};
    const sha256 = {};
    if (!Array.isArray(data)) return {};
    for (const release of data) {
      if (release.draft || typeof release.tag_name !== "string") continue;
      const version = release.tag_name.replace(/^v/i, "");
      // Prefer musl so the portable binary does not depend on the host glibc.
      const prefix = "rustfs-linux-x86_64-";
      const suffix = `-v${version}.zip`;
      const asset = release.assets?.find((a) => a.name === `${prefix}musl${suffix}`) ??
        release.assets?.find((a) => a.name === `${prefix}gnu${suffix}`);
      if (!asset?.browser_download_url) continue;
      versions[version] = asset.browser_download_url;
      const digest = /^sha256:([a-f0-9]{64})$/i.exec(asset.digest ?? "");
      if (digest) sha256[version] = digest[1].toLowerCase();
    }
    return { versions, sha256 };
  },

  github(repoPath, options = {}) {
    return fetchGithubReleases({
      repoPath,
      platform: "linux",
      options,
    });
  },

  elasticsearch() {
    return fetchElasticsearchReleases(
      (ver) =>
        `https://artifacts.elastic.co/downloads/elasticsearch/elasticsearch-${ver}-linux-x86_64.tar.gz`,
    );
  },
};

// === CẤU TRÚC DANH MỤC GỐC WINDOWS & LINUX ===

const PHP_VERSIONS = ["8.6", "8.5", "8.4", "8.3", "8.2"];

function createWindowsPhpApps(versions) {
  return versions.map((ver) => ({
    id: `php${ver.replace(".", "")}`,
    name: `PHP ${ver}`,
    description: `Hypertext Preprocessor v${ver}`,
    category: "runtime",
    group_name: "php",
    exec_file: "php-cgi.exe",
    cli_file: "php.exe",
    prefix: ver,
  }));
}

function createLinuxPhpApps(versions) {
  return versions.map((ver) => ({
    id: `php${ver.replace(".", "")}`,
    name: `PHP ${ver}`,
    description: `Hypertext Preprocessor v${ver}`,
    category: "runtime",
    group_name: "php",
    exec_file: "php-fpm",
    cli_file: "php",
    prefix: ver,
    versions: {},
  }));
}

const COMMON_APP_DEFINITIONS = {
  rust: {
    id: "rust",
    name: "Rust",
    description: "Rust toolchains with Cargo, rustfmt and Clippy.",
    category: "runtime",
    group_name: "rust",
  },
  pyenv: {
    id: "pyenv",
    name: "pyenv",
    description: "Python version management tool.",
    category: "runtime",
    group_name: "python",
    exec_file: null,
  },
  nodejs: {
    id: "nodejs",
    name: "Node.js",
    description: "JavaScript runtime built on Chrome's V8 engine.",
    category: "runtime",
    group_name: "nodejs",
  },
  nginx: {
    id: "nginx",
    name: "Nginx",
    description: "Lightweight, less memory, concurrent ability",
    category: "webserver",
    group_name: "webserver",
  },
  apache: {
    id: "apache",
    name: "Apache",
    description: "World No. 1 web server",
    category: "webserver",
    group_name: "webserver",
  },
  caddy: {
    id: "caddy",
    name: "Caddy",
    description: "Fast, extensible web server with a simple configuration",
    category: "webserver",
    group_name: "webserver",
  },
  mysql: {
    id: "mysql",
    name: "MySQL",
    description: "MySQL Community Server",
    category: "database",
    group_name: "database",
    default_username: "root",
    default_password: "",
  },
  mariadb: {
    id: "mariadb",
    name: "MariaDB",
    description: "MariaDB Database Server",
    category: "database",
    group_name: "database",
    default_username: "root",
    default_password: "",
  },
  redis: {
    id: "redis",
    name: "Redis",
    description: "High-performance in-memory data structure store.",
    category: "database",
    group_name: "redis",
  },
  mongodb: {
    id: "mongodb",
    name: "MongoDB",
    description: "NoSQL document-oriented database.",
    category: "database",
    group_name: "database",
  },
  postgresql: {
    id: "postgresql",
    name: "PostgreSQL",
    description: "Advanced open source relational database.",
    category: "database",
    group_name: "database",
  },
  phpMyAdmin: {
    id: "phpMyAdmin",
    name: "phpMyAdmin",
    description: "Web interface for MySQL and MariaDB.",
    category: "tool",
    group_name: "database",
    exec_file: "index.php",
    cli_file: "index.php",
  },
  rustfs: {
    id: "rustfs",
    name: "RustFS",
    description: "High-performance S3-compatible object storage server.",
    category: "storage",
    group_name: "storage",
    default_username: "rustfsadmin",
    default_password: "rustfsadmin",
    repo: "rustfs/rustfs",
    includePrereleases: true,
  },
  meilisearch: {
    id: "meilisearch",
    name: "Meilisearch",
    description: "A lightning-fast, open-source search engine.",
    category: "database",
    group_name: "meilisearch",
  },
  elasticsearch: {
    id: "elasticsearch",
    name: "Elasticsearch",
    description: "Distributed, RESTful search and analytics engine.",
    category: "database",
    group_name: "elasticsearch",
    default_username: "elastic",
  },
  bun: {
    id: "bun",
    name: "Bun",
    description: "Fast all-in-one JavaScript runtime & toolkit.",
    category: "runtime",
    group_name: "bun",
    repo: "oven-sh/bun",
  },
  deno: {
    id: "deno",
    name: "Deno",
    description: "A modern, secure runtime for JavaScript and TypeScript.",
    category: "runtime",
    group_name: "deno",
    repo: "denoland/deno",
  },
  go: {
    id: "go",
    name: "Go",
    description: "Go toolchain and standard library from go.dev.",
    category: "runtime",
    group_name: "go",
  },
  flutter: {
    id: "flutter",
    name: "Flutter",
    description: "Flutter SDK with its bundled Dart SDK.",
    category: "runtime",
    group_name: "flutter",
  },
  java: {
    id: "java",
    name: "Java",
    description: "Eclipse Temurin JDK from Adoptium.",
    category: "runtime",
    group_name: "java",
  },
};

function makeBinaryApp(base, execFile, cliFile, extra = {}) {
  const result = {
    id: base.id,
    name: extra.name || base.name,
    description: extra.description || base.description,
    category: base.category,
    group_name: base.group_name,
    exec_file: execFile,
    cli_file: cliFile,
  };
  if (base.default_username !== undefined) {
    result.default_username = base.default_username;
  }
  if (base.default_password !== undefined) {
    result.default_password = base.default_password;
  }
  if (extra.repo || base.repo) {
    result.repo = extra.repo || base.repo;
  }
  if (base.includePrereleases !== undefined) {
    result.includePrereleases = base.includePrereleases;
  }
  return result;
}

const baseWindowsApps = [
  {
    ...COMMON_APP_DEFINITIONS.pyenv,
    cli_file: "pyenv.bat",
    versions: {
      latest: "https://github.com/pyenv-win/pyenv-win/archive/master.zip",
    },
  },
  {
    ...makeBinaryApp(COMMON_APP_DEFINITIONS.rust, "rustc.exe", "cargo.exe"),
    versions: { stable: "https://static.rust-lang.org/rustup/archive/1.29.4/x86_64-pc-windows-msvc/rustup-init.exe" },
    sha256: { stable: "0dc87b5146cae6cc2f7dd73ba0c44d5937cdbb50b3937d6a5bb3b9a8f303876b" },
  },
  makeBinaryApp(COMMON_APP_DEFINITIONS.nodejs, "node.exe", "node.exe"),
  makeBinaryApp(COMMON_APP_DEFINITIONS.nginx, "nginx.exe", "nginx.exe", {
    repo: "nginx/nginx",
  }),
  makeBinaryApp(COMMON_APP_DEFINITIONS.apache, "httpd.exe", "httpd.exe"),
  makeBinaryApp(COMMON_APP_DEFINITIONS.caddy, "caddy.exe", "caddy.exe", {
    repo: "caddyserver/caddy",
  }),
  ...createWindowsPhpApps(PHP_VERSIONS),
  makeBinaryApp(COMMON_APP_DEFINITIONS.mysql, "mysqld.exe", "mysql.exe"),
  makeBinaryApp(COMMON_APP_DEFINITIONS.mariadb, "mariadbd.exe", "mariadb.exe"),
  makeBinaryApp(
    COMMON_APP_DEFINITIONS.redis,
    "redis-server.exe",
    "redis-cli.exe",
    {
      name: "Redis",
      description: "In-memory data structure store.",
      repo: "zkteco-home/redis-windows",
    },
  ),
  makeBinaryApp(COMMON_APP_DEFINITIONS.mongodb, "mongod.exe", "mongos.exe"),
  makeBinaryApp(COMMON_APP_DEFINITIONS.postgresql, "postgres.exe", "psql.exe"),
  {
    ...COMMON_APP_DEFINITIONS.phpMyAdmin,
    versions: {
      latest:
        "https://www.phpmyadmin.net/downloads/phpMyAdmin-latest-all-languages.zip",
      "5.2.3":
        "https://files.phpmyadmin.net/phpMyAdmin/5.2.3/phpMyAdmin-5.2.3-all-languages.zip",
      "6.0":
        "https://files.phpmyadmin.net/snapshots/phpMyAdmin-6.0+snapshot-all-languages.zip",
    },
  },
  {
    id: "heidisql",
    name: "HeidiSQL",
    description:
      "A powerful and easy-to-use tool for managing MySQL, MariaDB and PostgreSQL.",
    category: "tool",
    group_name: "database",
    exec_file: "heidisql.exe",
    cli_file: "heidisql.exe",
    repo: "HeidiSQL/HeidiSQL",
  },
  {
    id: "mongodb-compass",
    name: "MongoDB Compass",
    description: "The GUI for MongoDB.",
    category: "tool",
    group_name: "database",
    exec_file: "MongoDBCompass.exe",
    cli_file: "MongoDBCompass.exe",
    repo: "mongodb-js/compass",
  },
  makeBinaryApp(COMMON_APP_DEFINITIONS.rustfs, "rustfs.exe", "rustfs.exe"),
  makeBinaryApp(
    COMMON_APP_DEFINITIONS.meilisearch,
    "meilisearch.exe",
    "meilisearch.exe",
    {
      repo: "meilisearch/meilisearch",
    },
  ),
  makeBinaryApp(
    COMMON_APP_DEFINITIONS.elasticsearch,
    "elasticsearch.bat",
    "elasticsearch.bat",
  ),
  makeBinaryApp(COMMON_APP_DEFINITIONS.bun, "bun.exe", "bun.exe"),
  makeBinaryApp(COMMON_APP_DEFINITIONS.deno, "deno.exe", "deno.exe"),
  makeBinaryApp(
    COMMON_APP_DEFINITIONS.go,
    "go.exe",
    "go.exe",
    { repo: "golang/go" },
  ),
  makeBinaryApp(
    COMMON_APP_DEFINITIONS.flutter,
    "flutter.bat",
    "dart.bat",
    { repo: "flutter/flutter" },
  ),
  makeBinaryApp(COMMON_APP_DEFINITIONS.java, "java.exe", "javac.exe"),
];

const baseLinuxApps = [
  {
    id: "mongodb-compass",
    name: "MongoDB Compass",
    description: "The GUI for MongoDB.",
    category: "tool",
    group_name: "database",
    exec_file: "MongoDB Compass",
    repo: "mongodb-js/compass",
  },
  {
    ...COMMON_APP_DEFINITIONS.pyenv,
    cli_file: "pyenv",
    versions: {
      latest:
        "https://github.com/pyenv/pyenv/archive/refs/heads/master.tar.gz",
    },
  },
  {
    ...makeBinaryApp(COMMON_APP_DEFINITIONS.rust, "rustc", "cargo"),
    versions: { stable: "https://static.rust-lang.org/rustup/archive/1.29.4/x86_64-unknown-linux-gnu/rustup-init" },
    sha256: { stable: "dd881cd289f588cae10e098b675fe77e2dc66cba7246a2ef2381f33a0f363c13" },
  },
  makeBinaryApp(COMMON_APP_DEFINITIONS.nodejs, "node", "node"),
  makeBinaryApp(COMMON_APP_DEFINITIONS.caddy, "caddy", "caddy"),
  makeBinaryApp(COMMON_APP_DEFINITIONS.nginx, "nginx", "nginx"),
  { ...makeBinaryApp(COMMON_APP_DEFINITIONS.apache, "httpd", "httpd"), versions: {} },
  ...createLinuxPhpApps(PHP_VERSIONS),
  makeBinaryApp(COMMON_APP_DEFINITIONS.mysql, "mysqld", "mysql"),
  makeBinaryApp(COMMON_APP_DEFINITIONS.mariadb, "mariadbd", "mariadb"),
  { ...makeBinaryApp(COMMON_APP_DEFINITIONS.redis, "redis-server", "redis-cli"), versions: {} },
  makeBinaryApp(COMMON_APP_DEFINITIONS.mongodb, "mongod", "mongos"),
  { ...makeBinaryApp(COMMON_APP_DEFINITIONS.postgresql, "postgres", "psql"), versions: {} },
  {
    ...COMMON_APP_DEFINITIONS.phpMyAdmin,
    versions: {
      latest:
        "https://www.phpmyadmin.net/downloads/phpMyAdmin-latest-all-languages.zip",
      "5.2.2":
        "https://files.phpmyadmin.net/phpMyAdmin/5.2.2/phpMyAdmin-5.2.2-all-languages.zip",
    },
  },
  makeBinaryApp(COMMON_APP_DEFINITIONS.rustfs, "rustfs", "rustfs"),
  makeBinaryApp(
    COMMON_APP_DEFINITIONS.meilisearch,
    "meilisearch",
    "meilisearch",
  ),
  makeBinaryApp(
    COMMON_APP_DEFINITIONS.elasticsearch,
    "elasticsearch",
    "elasticsearch",
  ),
  makeBinaryApp(COMMON_APP_DEFINITIONS.bun, "bun", "bun"),
  makeBinaryApp(COMMON_APP_DEFINITIONS.deno, "deno", "deno"),
  makeBinaryApp(COMMON_APP_DEFINITIONS.go, "go", "go", { repo: "golang/go" }),
  makeBinaryApp(
    COMMON_APP_DEFINITIONS.flutter,
    "flutter",
    "dart",
    { repo: "flutter/flutter" },
  ),
  makeBinaryApp(COMMON_APP_DEFINITIONS.java, "java", "javac"),
];

// === HÀM THỰC THI CHÍNH ===

async function loadExistingCatalog(outputPath, existingPath) {
  try {
    return JSON.parse(await fs.readFile(outputPath, "utf8"));
  } catch (_) {
    // Primary output file not found or unreadable; fall back to existing template.
    try {
      return JSON.parse(await fs.readFile(existingPath, "utf8"));
    } catch (_ignored) {
      // Existing catalog file may not exist yet on initial run; safe to ignore.
      return null;
    }
  }
}

async function fetchAppVersions(app, fetchers, platformName) {
  try {
    if (fetchers[app.id]) {
      return await fetchers[app.id]();
    }
    if (app.prefix && fetchers.php) {
      return await fetchers.php(app.prefix);
    }
    if (app.repo && fetchers.github) {
      return await fetchers.github(app.repo, {
        includePrereleases: app.includePrereleases,
      });
    }
  } catch (err) {
    // An incomplete builder scan must never be published as availability: it
    // would silently drop every bundle the scan did not reach.
    if (fetchers.isBuilderBacked?.(app)) throw err;
    console.error(
      `[${platformName}] Lỗi khi lấy dữ liệu cho ${app.name}:`,
      err.message,
    );
  }
  return null;
}

function isPortablePhpApp(app) {
  return app.group_name === "php" && app.exec_file === "php-fpm";
}

// Linux Redis ships only as a portable builder archive; Windows keeps the
// third-party `zkteco-home/redis-windows` GitHub release fetcher.
function isPortableRedisApp(app) {
  return app.id === "redis" && app.exec_file === "redis-server";
}

function portableBundleRuntime(app) {
  if (isPortablePhpApp(app)) return "php";
  if (app.id === "apache" && app.exec_file === "httpd") return "apache";
  if (app.id === "postgresql" && app.exec_file === "postgres") return "postgresql";
  if (isPortableRedisApp(app)) return "redis";
  return null;
}

const PORTABLE_BUNDLE_ASSETS = Object.fromEntries(
  BUILDER_BUNDLES.map(({ runtime, pattern }) => [runtime, pattern]),
);

function checksumsForVersions(versions, checksums) {
  const selected = {};
  for (const version of Object.keys(versions)) {
    if (checksums[version]) selected[version] = checksums[version];
  }
  return selected;
}

function applyFetchedVersions(app, fetchedResult) {
  if (!fetchedResult) return;

  if (app.id === "mongodb" && fetchedResult.byDistro) {
    app.versions = sortVersionsObject(fetchedResult.versions);
    app.versions_by_distro = Object.fromEntries(MONGODB_LINUX_TARGETS
      .map((target) => [target, sortVersionsObject(fetchedResult.byDistro[target])]));
    return;
  }

  if (portableBundleRuntime(app)) {
    app.versions = Object.fromEntries(
      sortVersions(Object.keys(fetchedResult.versions ?? {}))
        .map((version) => [version, fetchedResult.versions[version]]),
    );
    app.sha256 = fetchedResult.sha256 ?? {};
    return;
  }

  if (app.id === "nodejs" && fetchedResult.versions) {
    app.versions = sortVersionsObject(fetchedResult.versions);
    if (
      fetchedResult.ltsLabels &&
      Object.keys(fetchedResult.ltsLabels).length > 0
    ) {
      app.lts_labels = fetchedResult.ltsLabels;
    }
    return;
  }

  // Fetchers that also report checksums return { versions, sha256 }; the
  // generic branch below would otherwise publish `sha256` as a version key.
  if (fetchedResult.versions && fetchedResult.sha256) {
    app.versions = sortVersionsObject(fetchedResult.versions);
    const sha256 = checksumsForVersions(app.versions, fetchedResult.sha256);
    if (Object.keys(sha256).length > 0) app.sha256 = sha256;
    return;
  }

  if (
    typeof fetchedResult === "object" &&
    Object.keys(fetchedResult).length > 0
  ) {
    app.versions = sortVersionsObject(fetchedResult);
  }
}

function applyCompassFallback(app, oldApp) {
  const source = Object.keys(app.versions ?? {}).length ? app : oldApp;
  const versions = {};
  const sha256 = {};
  for (const version of sortVersions(Object.keys(source?.versions ?? {}))) {
    const url = source.versions[version];
    const hash = source.sha256?.[version];
    if (!/^\d+\.\d+\.\d+$/.test(version) || url !== compassLinuxUrl(version) || !/^[a-f0-9]{64}$/i.test(hash ?? "")) continue;
    versions[version] = url;
    sha256[version] = hash.toLowerCase();
  }
  app.versions = versions;
  app.sha256 = sha256;
}

// Carry over a checksum only for an unchanged URL without a current digest.
function restoreUnchangedChecksums(sha256, versions, oldApp) {
  for (const [version, url] of Object.entries(versions)) {
    const oldHash = oldApp?.sha256?.[version];
    if (!sha256[version] && oldApp?.versions?.[version] === url && /^[a-f0-9]{64}$/i.test(oldHash ?? "")) {
      sha256[version] = oldHash.toLowerCase();
    }
  }
}

function applyPortableFallback(app, oldApp, fetchedResult, assetPattern) {
  if (fetchedResult == null) {
    app.versions = Object.fromEntries(
      sortVersions(Object.keys(oldApp?.versions ?? {}))
        .filter((version) =>
          (app.prefix == null || version.startsWith(`${app.prefix}.`)) &&
          builderBundleVersion(oldApp.versions[version], assetPattern) === version)
        .map((version) => [version, oldApp.versions[version]]),
    );
  }
  app.sha256 ??= {};
  restoreUnchangedChecksums(app.sha256, app.versions, oldApp);
  if (Object.keys(app.sha256).length === 0) delete app.sha256;
}

function applyFallbackVersions(app, oldData, fetchedResult = null) {
  const oldApp = oldData?.apps?.find((a) => a.id === app.id);
  if (app.id === "mongodb-compass" && app.exec_file === "MongoDB Compass") {
    applyCompassFallback(app, oldApp);
    return;
  }
  const runtime = portableBundleRuntime(app);
  if (runtime) {
    applyPortableFallback(app, oldApp, fetchedResult, PORTABLE_BUNDLE_ASSETS[runtime]);
    return;
  }

  if (app.id === "mongodb") {
    // A fresh distro map is authoritative, even if no version covers every target.
    if (app.versions_by_distro) return;
    if (oldApp?.versions_by_distro) app.versions_by_distro = oldApp.versions_by_distro;
  }

  if ((!app.versions || Object.keys(app.versions).length === 0) && oldApp?.versions) {
    // Legacy cached catalogs must never restore package-manager sentinels.
    app.versions = Object.fromEntries(Object.entries(oldApp.versions)
      .filter(([version, url]) =>
        typeof url === "string" && url.startsWith("https://") &&
        (app.id !== "nodejs" || STABLE_VERSION.test(version))));
    if (oldApp.lts_labels) {
      app.lts_labels = app.id === "nodejs"
        ? Object.fromEntries(Object.entries(oldApp.lts_labels)
          .filter(([version]) => Object.hasOwn(app.versions, version)))
        : oldApp.lts_labels;
    }
  }

  if (app.versions && oldApp?.sha256) {
    const sha256 = { ...app.sha256 };
    restoreUnchangedChecksums(sha256, app.versions, oldApp);
    if (Object.keys(sha256).length > 0) app.sha256 = sha256;
  }
}

async function updatePlatformCatalog({
  platformName,
  baseApps,
  fetchers,
  outputFileName,
  existingFileName,
}) {
  const outputPath = path.join(__dirname, outputFileName);
  const existingPath = path.join(__dirname, existingFileName);

  console.log(
    `[${new Date().toLocaleString()}] [${platformName}] Bắt đầu cập nhật dữ liệu...`,
  );

  const oldData = await loadExistingCatalog(outputPath, existingPath);
  const catalogObject = {
    version: "1.1.0",
    lastUpdated: "",
    apps: structuredClone(baseApps),
  };

  await Promise.all(
    catalogObject.apps.map(async (app) => {
      const fetched = await fetchAppVersions(app, fetchers, platformName);
      applyFetchedVersions(app, fetched);
      applyFallbackVersions(app, oldData, fetched);
    }),
  );

  const hasChanged =
    JSON.stringify(catalogObject.apps) !== JSON.stringify(oldData?.apps);

  // Every successful run must materialize the output the publication step
  // consumes; a fresh checkout has no generated file at all. Unchanged data
  // keeps the previously published timestamp so consumers do not see churn.
  catalogObject.lastUpdated = hasChanged || !oldData?.lastUpdated
    ? new Date().toISOString()
    : oldData.lastUpdated;
  await fs.writeFile(
    outputPath,
    JSON.stringify(catalogObject, null, 2),
    "utf8",
  );
  console.log(
    `[${new Date().toLocaleString()}] [${platformName}] Thành công: ${hasChanged ? "Đã cập nhật" : "Không có thay đổi, giữ nguyên"} ${outputFileName}.`,
  );
}

async function main() {
  // 1. Cập nhật Windows Catalog (new-apps.json)
  await updatePlatformCatalog({
    platformName: "Windows",
    baseApps: baseWindowsApps,
    fetchers: fetchersWindows,
    outputFileName: "new-apps.json",
    existingFileName: "apps.json",
  });

  // 2. Cập nhật Linux Catalog (new-apps-linux.json)
  await updatePlatformCatalog({
    platformName: "Linux",
    baseApps: baseLinuxApps,
    fetchers: fetchersLinux,
    outputFileName: "new-apps-linux.json",
    existingFileName: "apps-linux.json",
  });
}

if (require.main === module) {
  main().catch((error) => {
    console.error("Lỗi cập nhật tổng thể:", error);
    process.exitCode = 1;
  });
}
