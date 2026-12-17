import 'package:dev_stack/app/providers/system_bindings.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/core/database/app_database_provider.dart';
import 'package:dev_stack/features/system/data/desktop_system_probe.dart';
import 'package:dev_stack/features/system/domain/build_info.dart';
import 'package:dev_stack/features/system/presentation/providers/system_info_dependencies.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const fixtures = [
    (
      os: 'Linux',
      output: '[OS]\nName: Fixture Linux',
      installed: '/opt/devstack',
      profile: '/home/fixture/.local/share/devstack',
    ),
    (
      os: 'Windows',
      output: 'Host Name: FIXTURE\r\nOS Name: Windows\r\n',
      installed: r'C:\Tools\DevStack',
      profile: r'C:\Users\fixture\AppData\Roaming\DevStack',
    ),
  ];

  for (final fixture in fixtures) {
    test('${fixture.os} read uses but does not own the startup DB', () async {
      final db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
      addTearDown(db.close);
      final version = db.select('SELECT sqlite_version()').single.values.single;
      final at = DateTime(2026, 12, 16, 12, 30);
      var databaseReads = 0;
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWith((ref) {
            databaseReads++;
            return db;
          }),
          ...systemOverrides(
            probe: DesktopSystemProbe(
              readPlatformInfo: () async =>
                  (rawOutput: fixture.output, operatingSystem: fixture.os),
              readBuildInfo: () =>
                  BuildInfo.fromValues({'BUILD_SHA': 'abc123'}),
              readAppVersion: () async => '2.0.1+7',
              readDartVersion: () => '3.14.2',
              readAppPath: () => fixture.installed,
              readUserDataPath: () async => fixture.profile,
              clock: () => at,
            ),
          ),
        ],
      );
      try {
        final reader = container.read(systemInfoReaderProvider);
        expect(databaseReads, 0);

        final info = await reader();
        expect(databaseReads, 1);
        expect(info.sqliteVersion, version);
        expect(info.rawOutput, fixture.output);
        expect(info.operatingSystem, fixture.os);
        expect(info.buildInfo.sha, 'abc123');
        expect(info.appVersion, '2.0.1+7');
        expect(info.dartVersion, '3.14.2');
        expect(info.appPath, fixture.installed);
        expect(info.userDataPath, fixture.profile);
        expect(info.generatedAt, at);
      } finally {
        container.dispose();
      }
      expect(
        db.select('SELECT sqlite_version()').single.values.single,
        version,
      );
    });
  }

  test('failed package metadata leaves the report available', () async {
    final probe = DesktopSystemProbe(
      readPlatformInfo: () async => (rawOutput: '', operatingSystem: 'Linux'),
      readBuildInfo: () => BuildInfo.fromValues(const {}),
      readAppVersion: () async => throw StateError('package unavailable'),
      readDartVersion: () => '3.14.2',
      readAppPath: () => '/fixture',
      readUserDataPath: () async => '/fixture/profile',
    );
    final info = await probe.read(() => '3.50.0');
    expect(info.appVersion, 'unknown');
    expect(info.userDataPath, '/fixture/profile');
  });
}
