import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dev_stack/features/apps/data/apps_repository.dart';
import 'package:dev_stack/features/apps/domain/installed_app.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/features/apps/data/sqlite_installed_apps_store.dart';
import 'package:path/path.dart' as p;

const _catalogUrl = 'https://example.test/catalog.json';

class _CatalogAdapter implements HttpClientAdapter {
  final String body;
  _CatalogAdapter(this.body);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.uri.toString() != _catalogUrl) {
      throw StateError('Unexpected catalog request: ${options.uri}');
    }
    return ResponseBody.fromString(
      body,
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

String _catalog(List<Map<String, dynamic>> apps) =>
    jsonEncode({'version': 'test', 'apps': apps});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final catalogFileName = AppsRepository.catalogFileNameFor(
    isLinux: Platform.isLinux,
  );
  late Directory supportDir;
  late File cache;

  setUp(() {
    supportDir = Directory.systemTemp.createTempSync('devstack_catalog_');
    cache = File(p.join(supportDir.path, catalogFileName));
  });

  tearDown(() => supportDir.deleteSync(recursive: true));

  AppsRepository repository(String responseBody, [AppDatabase? db]) =>
      AppsRepository.withDependencies(
        db,
        dio: Dio()..httpClientAdapter = _CatalogAdapter(responseBody),
        supportDirectory: () async => supportDir,
      );

  test(
    'invalid downloaded catalog does not replace the cached catalog',
    () async {
      const previous = '{"apps":[{"id":"nginx","name":"Nginx"}]}';
      cache.writeAsStringSync(previous);
      final invalid = _catalog([
        {'id': 'redis', 'category': 'database', 'versions': {}},
      ]);

      await expectLater(
        repository(invalid).updateAppListFromUrl(_catalogUrl),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('name'),
          ),
        ),
      );
      expect(cache.readAsStringSync(), previous);
    },
  );

  test('valid downloaded catalog is saved', () async {
    final valid = _catalog([
      {'id': 'redis', 'name': 'Redis', 'category': 'database', 'versions': {}},
    ]);

    await repository(valid).updateAppListFromUrl(_catalogUrl);

    expect(jsonDecode(cache.readAsStringSync()), jsonDecode(valid));
  });

  const malformedCatalogs = {
    'invalid JSON': '{',
    'null root': 'null',
    'missing apps': '{}',
    'non-list apps': '{"apps":"redis"}',
    'non-object app': '{"apps":[null]}',
    'invalid optional string':
        '{"apps":[{"id":"redis","name":"Redis","description":42}]}',
    'invalid category element':
        '{"apps":[{"id":"redis","name":"Redis","category":[null]}]}',
  };
  for (final entry in malformedCatalogs.entries) {
    test('rejects ${entry.key} without replacing the cache', () async {
      const previous = '{"apps":[{"id":"nginx","name":"Nginx"}]}';
      cache.writeAsStringSync(previous);

      await expectLater(
        repository(entry.value).updateAppListFromUrl(_catalogUrl),
        entry.key == 'invalid JSON'
            ? throwsA(isA<Exception>())
            : throwsFormatException,
      );

      expect(cache.readAsStringSync(), previous);
    });
  }

  AppDatabase openTestDatabase() {
    final db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
    addTearDown(db.close);
    return db;
  }

  final skipLinuxIntegration = !Platform.isLinux
      ? 'Requires the Linux catalog'
      : false;

  test('legacy Linux cache adds bundled Rust and Compass and retains its installed state', () async {
    final db = openTestDatabase();
    final location = p.join(supportDir.path, 'installed', 'compass');
    final executable = p.join(location, 'MongoDB Compass');
    SqliteInstalledAppsStore(db).save(
      InstalledApp(
        appId: 'mongodb-compass',
        appName: 'MongoDB Compass',
        location: location,
        status: 'stopped',
        version: '1.53.2',
        execFilePath: executable,
      ),
    );

    final legacy = _catalog([
      {
        'id': 'redis',
        'name': 'Cached Redis',
        'versions': {'9.0.0': 'https://example.test/redis.tar.gz'},
      },
    ]);
    cache.writeAsStringSync(legacy);

    final apps = await repository('{}', db).getAll();
    expect(
      apps.map((app) => app.appId),
      unorderedEquals(['redis', 'mongodb-compass', 'rust']),
    );
    final redis = apps.singleWhere((app) => app.appId == 'redis');
    expect(redis.name, 'Cached Redis');
    expect(redis.versionLinks, {'9.0.0': 'https://example.test/redis.tar.gz'});
    final compass = apps.singleWhere((app) => app.appId == 'mongodb-compass');
    expect(compass.isInstalled, isTrue);
    expect(compass.installedVersion, '1.53.2');
    expect(compass.location, location);
    expect(compass.execFilePath, executable);
    expect(compass.versions, isNotEmpty);
    expect(cache.readAsStringSync(), legacy);
  }, skip: skipLinuxIntegration);

  test(
    'Linux cache with Compass keeps its own version without duplicates',
    () async {
      final db = openTestDatabase();
      cache.writeAsStringSync(
        _catalog([
          {
            'id': 'mongodb-compass',
            'name': 'Cached Compass',
            'versions': {
              '1.88.0': 'https://github.com/mongodb-js/compass/releases/download/v1.88.0/mongodb-compass-1.88.0-linux-x64.tar.gz',
            },
            'sha256': {'1.88.0': 'a' * 64},
          },
        ]),
      );

      final apps = await repository('{}', db).getAll();
      expect(apps.map((a) => a.appId), unorderedEquals(['mongodb-compass','rust']));
      final compass = apps.singleWhere((a) => a.appId == 'mongodb-compass');
      expect(compass.appId, 'mongodb-compass');
      expect(compass.name, 'Cached Compass');
      expect(compass.versions, ['1.88.0']);
      expect(compass.versionSha256, {'1.88.0': 'a' * 64});
    },
    skip: skipLinuxIntegration,
  );

  test(
    'reuses a legacy Linux download with the latest installed state',
    () async {
      final db = openTestDatabase();
      final location = p.join(supportDir.path, 'installed', 'compass');
      final executable = p.join(location, 'MongoDB Compass');
      SqliteInstalledAppsStore(db).save(
        InstalledApp(
          appId: 'mongodb-compass',
          appName: 'MongoDB Compass',
          location: location,
          status: 'stopped',
          version: '1.53.2',
          execFilePath: executable,
        ),
      );

      final legacyDownload = _catalog([
        {
          'id': 'redis',
          'name': 'Downloaded Redis',
          'versions': {'9.0.1': 'https://example.test/redis.tar.gz'},
        },
      ]);

      final repo = repository(legacyDownload, db);
      await repo.updateAppListFromUrl(_catalogUrl);
      final installedCompass = SqliteInstalledAppsStore(db)
          .list()
          .firstWhere((row) => row.appId == 'mongodb-compass');
      installedCompass.version = '1.53.3';
      SqliteInstalledAppsStore(db).save(installedCompass);
      SqliteInstalledAppsStore(db).save(
        InstalledApp(
          appId: 'redis',
          appName: 'Redis',
          location: p.join(supportDir.path, 'installed', 'redis'),
          status: 'stopped',
          version: '9.0.1',
        ),
      );

      // The working cache must remain the downloaded payload; overlaying
      // bundled Compass is a load-time merge, not a cache rewrite.
      expect(cache.readAsStringSync(), legacyDownload);

      // The next load can reuse the catalog without rereading the cache,
      // but must still reflect the latest installation state.
      cache.deleteSync();
      final apps = await repo.getAll();

      expect(
        apps.map((app) => app.appId),
        containsAll(['redis', 'mongodb-compass']),
      );
      final redis = apps.singleWhere((app) => app.appId == 'redis');
      expect(redis.name, 'Downloaded Redis');
      expect(redis.isInstalled, isTrue);
      expect(redis.installedVersion, '9.0.1');
      expect(redis.versionLinks, {
        '9.0.1': 'https://example.test/redis.tar.gz',
      });
      final compass = apps.singleWhere((app) => app.appId == 'mongodb-compass');
      expect(compass.isInstalled, isTrue);
      expect(compass.installedVersion, '1.53.3');
      expect(compass.location, location);
      expect(compass.execFilePath, executable);
      expect(compass.versions, isNotEmpty);
    },
    skip: skipLinuxIntegration,
  );

  test('invalid cached catalog falls back to the bundled catalog', () async {
    final db = openTestDatabase();
    final invalid = _catalog([
      {'id': 'redis', 'category': 'database', 'versions': {}},
    ]);
    cache.writeAsStringSync(invalid);

    final apps = await repository('{}', db).getAll();

    expect(apps.singleWhere((app) => app.appId == 'redis').name, 'Redis');
    expect(cache.readAsStringSync(), invalid);
  });
}
