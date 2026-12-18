import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:dev_stack/features/apps/data/apps_repository.dart';

void main() {
  Future<List<Map<String, dynamic>>> loadApps() async {
    final data = jsonDecode(
      await File('assets/data/apps-linux.json').readAsString(),
    );
    return (data['apps'] as List).cast<Map<String, dynamic>>();
  }

  test(
    'Linux catalog contains only archive definitions and HTTPS downloads',
    () async {
      final apps = await loadApps();
      expect(
        apps.map((a) => a['id']),
        containsAll([
          'nodejs',
          'caddy',
          'mysql',
          'pyenv',
          'apache',
          'redis',
          'postgresql',
        ]),
      );
      for (final app in apps) {
        expect(app['name'], isNotEmpty);
        expect(app['install_method'], isNot('package_manager'));
        expect(app.containsKey('package_manager_commands'), isFalse);
        expect(app['versions'], isA<Map>());
        for (final entry in (app['versions'] as Map).entries) {
          expect(entry.key, isNotEmpty);
          expect(entry.value, startsWith('https://'));
        }
        for (final key in ['exec_file', 'cli_file']) {
          final name = app[key] as String?;
          if (name != null) {
            expect(name.endsWith('.exe') || name.endsWith('.bat'), isFalse);
          }
        }
      }
    },
  );

  for (final file in ['apps.json', 'apps-linux.json', 'new-apps.json']) {
    test('$file lists only stable Node.js versions', () async {
      final catalog = jsonDecode(
        await File('assets/data/$file').readAsString(),
      );
      final node = (catalog['apps'] as List).singleWhere(
        (entry) => entry['id'] == 'nodejs',
      );
      final versions = (node['versions'] as Map).keys;
      expect(versions, isNotEmpty);
      expect(versions, everyElement(matches(r'^\d+\.\d+\.\d+$')));
    });
  }

  test('bundled RustFS uses a versioned ZIP with a checksum', () async {
    final app = (await loadApps()).singleWhere((a) => a['id'] == 'rustfs');
    final versions = app['versions'] as Map;
    expect(versions, isNotEmpty);
    for (final entry in versions.entries) {
      expect(
        entry.value,
        'https://github.com/rustfs/rustfs/releases/download/${entry.key}/rustfs-linux-x86_64-musl-v${entry.key}.zip',
      );
      expect((app['sha256'] as Map)[entry.key], matches(r'^[a-f0-9]{64}$'));
    }
  });

  test(
    'bundled MongoDB does not offer Ubuntu 20.04 a missing archive',
    () async {
      final catalog = await loadApps();
      final focal = AppsRepository.mergeAppsCatalog(
        catalog,
        {},
        mongoDistro: 'ubuntu2004',
      ).singleWhere((app) => app.appId == 'mongodb');
      final noble = AppsRepository.mergeAppsCatalog(
        catalog,
        {},
        mongoDistro: 'ubuntu2404',
      ).singleWhere((app) => app.appId == 'mongodb');
      expect(noble.versions.first, '9.0.9');
      expect(focal.versions, isNot(contains('9.0.9')));
      expect(
        focal.versionLinks[focal.versions.first],
        contains('-ubuntu2004-'),
      );
    },
  );

  test('Compass is an installable Linux GUI with an official checksum', () async {
    final app = (await loadApps()).singleWhere(
      (a) => a['id'] == 'mongodb-compass',
    );
    expect(app['category'], 'tool');
    expect(app['exec_file'], 'MongoDB Compass');
    expect(app['cli_file'], isNull);
    expect(app['versions'], isNotEmpty);
    for (final entry in (app['versions'] as Map).entries) {
      expect(
        entry.value,
        'https://github.com/mongodb-js/compass/releases/download/v${entry.key}/mongodb-compass-${entry.key}-linux-x64.tar.gz',
      );
      expect((app['sha256'] as Map)[entry.key], matches(r'^[a-f0-9]{64}$'));
    }
  });

  test('PHP archive definitions use unversioned bundle launchers', () async {
    final apps = await loadApps();
    final php = apps.where((a) => a['group_name'] == 'php');
    expect(
      php.map((app) => app['id']),
      unorderedEquals(['php82', 'php83', 'php84', 'php85', 'php86']),
    );
    for (final app in php) {
      expect(app['exec_file'], 'php-fpm');
      expect(app['cli_file'], 'php');
      for (final url in (app['versions'] as Map).values) {
        expect(
          url,
          startsWith(
            'https://github.com/ngotuananh101/devstack-app-builder/releases/download/',
          ),
        );
        expect(
          url,
          matches(
            r'php-\d+\.\d+\.\d+-musl-dynamic-x86_64-[a-f0-9]{16}\.tar\.gz$',
          ),
        );
      }
    }
  });

  test('builder runtimes are installable from musl bundles', () async {
    final apps = await loadApps();
    for (final id in ['apache', 'php84', 'postgresql', 'redis']) {
      final app = apps.firstWhere((a) => a['id'] == id);
      expect(app['versions'], isNotEmpty, reason: '$id must be installable');
      for (final url in (app['versions'] as Map).values) {
        expect(
          url,
          startsWith(
            'https://github.com/ngotuananh101/devstack-app-builder/releases/download/',
          ),
        );
      }
    }
    final postgresql = apps.firstWhere((a) => a['id'] == 'postgresql');
    for (final url in (postgresql['versions'] as Map).values) {
      expect(
        url,
        matches(
          r'postgresql-\d+(?:\.\d+)+-musl-dynamic-x86_64-[a-f0-9]{16}\.tar\.gz$',
        ),
      );
    }
  });

  test('nginx still points at Jirutka static binaries', () async {
    final nginx = (await loadApps()).firstWhere((a) => a['id'] == 'nginx');
    expect(nginx['versions'], isNotEmpty);
    for (final url in (nginx['versions'] as Map).values) {
      expect(
        url,
        startsWith('https://jirutka.github.io/nginx-binaries/nginx-'),
      );
      expect(url, contains('-x86_64-linux'));
    }
  });

  test('catalog filenames remain platform-specific', () {
    expect(AppsRepository.catalogFileNameFor(isLinux: true), 'apps-linux.json');
    expect(AppsRepository.catalogFileNameFor(isLinux: false), 'apps.json');
  });

  test('new-apps-linux.json is byte-identical to apps-linux.json', () async {
    final primary = await File('assets/data/apps-linux.json').readAsBytes();
    final staged = await File('assets/data/new-apps-linux.json').readAsBytes();
    expect(staged, equals(primary));
  });

  test('builder runtimes carry a 64-hex sha256 for every version', () async {
    final apps = await loadApps();
    for (final id in ['apache', 'php84', 'postgresql', 'redis']) {
      final app = apps.firstWhere((a) => a['id'] == id);
      final versions = (app['versions'] as Map).keys.cast<String>();
      final digests = app['sha256'] as Map;
      expect(versions, isNotEmpty, reason: '$id must have versions');
      for (final version in versions) {
        final digest = digests[version];
        expect(
          digest,
          isA<String>(),
          reason: '$id $version must carry a sha256',
        );
        expect(
          digest,
          matches(RegExp(r'^[a-f0-9]{64}$')),
          reason: '$id $version sha256 must be 64 lowercase hex chars',
        );
      }
    }
  });
}
