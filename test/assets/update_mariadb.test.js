"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const { fixtureDir, loadUpdater, plain, response } = require("./updater_test_helpers.cjs");

test("MariaDB Linux selects server archives instead of plugins with the same suffix", async (t) => {
  const rootApi = "https://downloads.mariadb.org/rest-api/mariadb/";
  const majorApi = "https://downloads.mariadb.org/rest-api/mariadb/11.4";

  const rootPayload = {
    major_releases: [
      { release_id: "11.4", release_status: "Active" },
      { release_id: "11.5", release_status: "Preview" },
    ],
  };

  const httpUrl = "http://mirror.mariadb.org/11.4.5/mariadb-11.4.5-linux-systemd-x86_64.tar.gz";
  const expectedHttpsUrl = "https://mirror.mariadb.org/11.4.5/mariadb-11.4.5-linux-systemd-x86_64.tar.gz";
  const alreadyHttpsUrl = "https://downloads.mariadb.org/f/mariadb-11.4.4/mariadb-11.4.4-linux-systemd-x86_64.tar.gz";

  const majorPayload = {
    releases: {
      "11.4.5": {
        files: [
          {
            file_name: "mariadb-plugin-tidesdb-11.4.5-linux-systemd-x86_64.tar.gz",
            file_download_url: "https://mirror.mariadb.org/11.4.5/mariadb-plugin-tidesdb-11.4.5-linux-systemd-x86_64.tar.gz",
          },
          {
            file_name: "mariadb-11.4.5-linux-systemd-x86_64.tar.gz",
            file_download_url: httpUrl,
          },
        ],
      },
      "11.4.4": {
        files: [
          {
            file_name: "mariadb-11.4.4-linux-systemd-x86_64.tar.gz",
            file_download_url: alreadyHttpsUrl,
          },
        ],
      },
    },
  };

  const fakeFetch = async (url) => {
    if (url === rootApi) return response(rootPayload);
    if (url === majorApi) return response(majorPayload);
    throw new Error(`Unexpected request: ${url}`);
  };

  const u = loadUpdater(fakeFetch, fixtureDir(t));

  const versionsLinux = await u.fetchersLinux.mariadb();
  assert.deepEqual(plain(versionsLinux), {
    "11.4.5": expectedHttpsUrl,
    "11.4.4": alreadyHttpsUrl,
  });
});
