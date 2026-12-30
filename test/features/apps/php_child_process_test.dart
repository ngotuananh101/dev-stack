import 'dart:io';

import 'package:dev_stack/app/providers/desktop_bindings.dart';
import 'package:dev_stack/core/config/app_config.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/core/database/app_database_provider.dart';
import 'package:dev_stack/core/database/database_bootstrap.dart';
import 'package:dev_stack/core/services/log_service.dart';
import 'package:dev_stack/core/services/path_service.dart';
import 'package:dev_stack/features/apps/data/app_installer_service.dart';
import 'package:dev_stack/features/apps/data/sqlite_installed_apps_store.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/apps/domain/installed_app.dart';
import 'package:dev_stack/features/settings/application/base_directory_ports.dart';
import 'package:dev_stack/features/settings/application/migrate_base_directory.dart';
import 'package:dev_stack/features/settings/domain/base_directory_migration.dart';
import 'package:dev_stack/features/settings/presentation/providers/settings_dependencies.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../helpers/php_bundle_fixture.dart';

class _NoHostChanges implements BaseDirectoryEnvironment {
  @override
  Future<void> rewrite(String oldDir, String newDir) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const tool = String.fromEnvironment(
    'PONTA_PATCHELF',
    defaultValue: '/usr/bin/patchelf',
  );
  const loader = 'lib/musl/ld-musl-x86_64.so.1';
  const relative = 'apps/php84/8.4.27';
  late Directory temp;
  late String base;
  late String root;
  late File binary;
  late DatabaseBootstrap session;

  Future<String> interpreter(File file) async {
    final result = await Process.run(tool, ['--print-interpreter', file.path]);
    expect(result.exitCode, 0, reason: result.stderr.toString());
    return result.stdout.toString().trim();
  }

  Future<void> configure() => AppInstallerService(LogService())
      .configurePhpBundle(
        AppModel(
          appId: 'php84',
          name: 'PHP',
          categories: ['runtime'],
          groupName: 'php',
        ),
        root,
        '8.4.27',
        (_) {},
      );

  DatabaseBootstrap bootstrap() => DatabaseBootstrap(
    supportDirectory: () async => temp,
    defaultBaseDir: base,
    initializeProfile: initializeDesktopProfile,
  );

  setUp(() async {
    final previous = AppConfig.baseDir;
    final overrides = HttpOverrides.current;
    temp = await Directory.systemTemp.createTemp('php child ');
    addTearDown(() async {
      AppConfig.initialize(baseDir: previous);
      HttpOverrides.global = overrides;
      await temp.delete(recursive: true);
    });
    base = p.join(temp.path, 'old base');
    AppConfig.initialize(baseDir: base);
    root = p.join(base, relative);
    await Directory(p.dirname(root)).create(recursive: true);
    createPhpBundleFixture(temp).renameSync(root);
    // Use a real, harmless dynamic ELF and its own loader as a stand-in for PHP.
    final target = p.join(root, 'libexec/php');
    await File(target).delete();
    binary = await File('/bin/sh').copy(target);
    expect((await Process.run(binary.path, ['-c', 'exit 0'])).exitCode, 0);
    final bundled = File(p.join(root, loader));
    await bundled.parent.create(recursive: true);
    await File(await interpreter(binary)).copy(bundled.path);
    final result = await Process.run(tool, [
      '--set-interpreter',
      '/missing/$loader',
      binary.path,
    ]);
    expect(result.exitCode, 0, reason: result.stderr.toString());
    session = bootstrap();
    addTearDown(() => session.close());
  });

  Future<AppDatabase> register() async {
    final db = await session.open();
    SqliteInstalledAppsStore(db).save(
      InstalledApp(
        appId: 'php84',
        appName: 'PHP',
        status: 'stopped',
        location: root,
        groupName: 'php',
        version: '8.4.27',
      ),
    );
    return db;
  }

  Future<int> execute(File file) async => (await Process.run('/bin/sh', [
    '-c',
    r'exec "$1" -c true',
    'sh',
    file.path,
  ])).exitCode;

  MigrateBaseDirectory migration(AppDatabase db) {
    final scope = ProviderContainer.test(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ...settingsOverrides(),
      ],
    );
    return MigrateBaseDirectory(
      files: scope.read(baseDirectoryFilesProvider),
      environment: _NoHostChanges(),
      rewriteStoredPaths: scope.read(settingsPathRewriterProvider),
      logInfo: (_) {},
      logError: (_) {},
    );
  }

  group(
    'Linux PHP_BINARY',
    () {
      test(
        'installation makes the CLI directly executable by a shell',
        () async {
          expect(await execute(binary), 127);
          await configure();
          expect(await execute(binary), 0);
          expect(await interpreter(binary), p.join(root, loader));
        },
      );

      test('startup repairs registered PHP before publishing the profile, only once', () async {
        await register();
        session.close();
        session = bootstrap();
        await session.open();
        expect(await execute(binary), 0);
        final marker = DateTime.utc(2020);
        await binary.setLastModified(marker);
        session.close();
        session = bootstrap();
        await session.open();
        expect((await binary.lastModified()).toUtc(), marker);
      });

      test('a damaged installation and unavailable log directory cannot block startup', () async {
        final db = await register();
        await File(p.join(root, loader)).delete();
        await File(AppConfig.logsDir).create();
        session.close();
        session = bootstrap();
        expect(await session.open(), isNot(same(db)));
        expect(await interpreter(binary), '/missing/$loader');
      });

      test('migration rebases the interpreter and PHP shim without changing the original', () async {
        final db = await register();
        await configure();
        await Directory(AppConfig.binDir).create();
        await PathService.createLinuxSymlinkOrShim(
          AppConfig.binDir,
          'php',
          p.join(root, 'bin/php'),
        );
        final next = p.join(temp.path, "user's longer base");
        expect(
          await migration(db)(base, next),
          BaseDirectoryMigrationStatus.migrated,
        );
        expect(await interpreter(binary), p.join(root, loader));
        await Directory(base).rename('$base.removed');
        final moved = File(p.join(next, relative, 'libexec/php'));
        expect(await execute(moved), 0);
        expect(await interpreter(moved), p.join(next, relative, loader));
        expect((await Process.run(p.join(next, 'bin/php'), [])).exitCode, 0);
        expect(
          SqliteInstalledAppsStore(db).list().single.location,
          p.join(next, relative),
        );
      });

      test('missing loader aborts migration before metadata moves', () async {
        final db = await register();
        await File(p.join(root, loader)).delete();
        expect(
          await migration(db)(base, p.join(temp.path, 'new')),
          BaseDirectoryMigrationStatus.failed,
        );
        expect(SqliteInstalledAppsStore(db).list().single.location, root);
      });

      test('never redirects an external loader symlink or alters the binary on error', () async {
        final path = p.join(root, loader);
        final outside = await File(path).rename(p.join(temp.path, 'outside'));
        await Link(path).create(outside.path);
        final before = await binary.readAsBytes();
        await expectLater(configure(), throwsFormatException);
        expect(await binary.readAsBytes(), before);
      });
    },
    skip: !Platform.isLinux || !File(tool).existsSync()
        ? 'Requires Linux and patchelf'
        : false,
  );
}
