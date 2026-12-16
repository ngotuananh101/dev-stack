import 'dart:io';

import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/features/apps/data/sqlite_installed_apps_store.dart';
import 'package:dev_stack/features/apps/domain/installed_app.dart';
import 'package:dev_stack/features/settings/application/base_directory_ports.dart';
import 'package:dev_stack/features/settings/domain/base_directory_migration.dart';
import 'package:dev_stack/features/settings/application/migrate_base_directory.dart';
import 'package:dev_stack/features/settings/data/file_base_directory_migrator.dart';
import 'package:dev_stack/features/sites/data/sqlite_sites_store.dart';
import 'package:dev_stack/features/sites/domain/site_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Stands in for the process environment: no PowerShell, no host config.
class _Environment implements BaseDirectoryEnvironment {
  final writes = <(String, String)>[];

  @override
  Future<void> rewrite(String oldDir, String newDir) async {
    writes.add((oldDir, newDir));
  }
}

void main() {
  late Directory root;
  late Directory oldDir;
  late Directory newDir;
  late List<String> info;
  late List<String> errors;
  late _Environment environment;

  setUp(() {
    root = Directory.systemTemp.createTempSync('devstack-migrate-');
    oldDir = Directory(p.join(root.path, 'old'))..createSync(recursive: true);
    newDir = Directory(p.join(root.path, 'new'));
    info = <String>[];
    errors = <String>[];
    environment = _Environment();
  });

  tearDown(() => root.deleteSync(recursive: true));

  MigrateBaseDirectory workflow({
    BaseDirectoryFiles? files,
    void Function(String oldDir, String newDir)? rewriteStoredPaths,
  }) => MigrateBaseDirectory(
    files: files ?? const FileBaseDirectoryMigrator(),
    environment: environment,
    rewriteStoredPaths: rewriteStoredPaths ?? (_, _) {},
    logInfo: info.add,
    logError: errors.add,
  );

  test(
    'a missing source skips every stage and reports sourceMissing',
    () async {
      final status = await workflow().call(
        p.join(root.path, 'absent'),
        newDir.path,
      );

      expect(status, BaseDirectoryMigrationStatus.sourceMissing);
      expect(environment.writes, isEmpty);
      expect(
        info,
        contains(
          'Source directory does not exist: '
          '${p.join(root.path, 'absent')}',
        ),
      );
    },
  );

  test('copies the tree and rewrites config paths in a temp dir', () async {
    File(p.join(oldDir.path, 'nginx.conf'))
        .writeAsStringSync('root ${oldDir.path}/www;');
    File(p.join(oldDir.path, 'binary-free'))
        .writeAsStringSync('#!/bin/sh\nexec ${oldDir.path}/bin/php');
    Directory(p.join(oldDir.path, 'bin')).createSync();
    File(p.join(oldDir.path, 'bin', 'php')).writeAsBytesSync([0x7f, 0, 0x45]);

    final status = await workflow().call(oldDir.path, newDir.path);

    expect(status, BaseDirectoryMigrationStatus.migrated);
    expect(
      File(p.join(newDir.path, 'nginx.conf')).readAsStringSync(),
      'root ${newDir.path}/www;',
    );
    expect(environment.writes, [(oldDir.path, newDir.path)]);
    expect(info, contains('Migration completed successfully.'));
  });

  test(
    'a throwing stage reports failed and keeps later stages from running',
    () async {
      final files = _FailingFiles();

      final status = await workflow(files: files)
          .call(oldDir.path, newDir.path);

      expect(status, BaseDirectoryMigrationStatus.failed);
      expect(environment.writes, isEmpty);
      expect(errors.single, startsWith('Migration failed:'));
    },
  );

  group('stored-path transaction', () {
    late AppDatabase db;

    setUp(() {
      db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
      SqliteInstalledAppsStore(db).save(
        InstalledApp(
          appId: 'nginx',
          appName: 'Nginx',
          location: p.join(oldDir.path, 'apps', 'nginx'),
          status: 'stopped',
          version: '1.24',
        ),
      );
      SqliteSitesStore(db).insert(
        SiteModel(domain: 'site.test', rootDir: p.join(oldDir.path, 'www')),
      );
    });

    tearDown(() => db.close());

    void rewrite(String oldPath, String newPath) {
      String rewriteOne(String value) =>
          FileBaseDirectoryMigrator.replacePathPrefix(value, oldPath, newPath);
      db.write(() {
        SqliteInstalledAppsStore(db).rewritePaths(rewriteOne);
        SqliteSitesStore(db).rewritePaths(rewriteOne);
      });
    }

    test('both stores move together in one transaction', () {
      rewrite(oldDir.path, newDir.path);

      expect(
        SqliteInstalledAppsStore(db).list().single.location,
        p.join(newDir.path, 'apps', 'nginx'),
      );
      expect(
        SqliteSitesStore(db).list().single.rootDir,
        p.join(newDir.path, 'www'),
      );
    });

    test('a second-write failure rolls back the first store', () {
      final beforeApp = SqliteInstalledAppsStore(db).list().single.location;

      expect(
        () => db.write(() {
          SqliteInstalledAppsStore(db).rewritePaths(
            (value) => FileBaseDirectoryMigrator.replacePathPrefix(
              value,
              oldDir.path,
              newDir.path,
            ),
          );
          // The site store fails after the app store already wrote.
          SqliteSitesStore(db).rewritePaths((_) => throw StateError('boom'));
        }),
        throwsStateError,
      );

      expect(SqliteInstalledAppsStore(db).list().single.location, beforeApp);
      expect(
        SqliteSitesStore(db).list().single.rootDir,
        p.join(oldDir.path, 'www'),
      );
    });
  });
}

class _FailingFiles implements BaseDirectoryFiles {
  @override
  bool sourceExists(String directory) => true;

  @override
  Future<void> copy(String oldDir, String newDir) async {
    throw StateError('copy failed');
  }

  @override
  Future<void> rewriteConfigs(String oldDir, String newDir) async {}
}
