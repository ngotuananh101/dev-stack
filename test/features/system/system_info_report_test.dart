import 'package:dev_stack/features/system/domain/build_info.dart';
import 'package:dev_stack/features/system/domain/system_info.dart';
import 'package:dev_stack/features/system/presentation/system_info_report.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('packaged Windows report preserves CRLF and runtime labels', () {
    final report = formatSystemInfoReport(
      SystemInfo(
        rawOutput: 'Host Name: FIXTURE\r\nOS Name: Windows\r\n',
        operatingSystem: 'Windows',
        buildInfo: const BuildInfo(
          buildTime: '2026-11-10T07:12:44Z',
          sha: '0ca2be6',
          branch: 'main',
          frameworkVersion: '3.50.2',
          frameworkRevision: '0123456789abcdef',
          engineRevision: 'fedcba9876543210',
          engineCommitDate: '2026-11-10T00:00:00Z',
        ),
        appVersion: '1.2.0+3',
        dartVersion: '3.14.2',
        sqliteVersion: '3.50.0',
        appPath: r'C:\Fixture\DevStack',
        userDataPath: r'C:\Fixture\AppData',
        generatedAt: DateTime(2026, 11, 10, 7, 30),
      ),
    );

    expect(
      report,
      '============================================================\n'
      'SYSTEM INFORMATION\n'
      '============================================================\n\n'
      'Host Name: FIXTURE\r\nOS Name: Windows\r\n\n\n'
      '============================================================\n'
      '[APPLICATION]\n'
      'App Version         : 1.2.0+3\n'
      'Framework           : Flutter 3.50.2 (Windows) rev 0123456789\n'
      'Dart SDK            : 3.14.2\n'
      'Database            : SQLite 3.50.0\n'
      'Engine              : Flutter Engine rev fedcba9876 (2026-11-10)\n'
      'App Path            : C:\\Fixture\\DevStack\n'
      'User Data           : C:\\Fixture\\AppData\n\n'
      '[BUILD]\n'
      'Build Time          : 2026-11-10T07:12:44Z\n'
      'Build SHA           : 0ca2be6 (main, clean)\n\n'
      '============================================================\n'
      'Generated at: 2026-11-10 07:30:00\n'
      '============================================================\n',
    );
  });

  test('development Linux report keeps its structured block and fallbacks', () {
    final report = formatSystemInfoReport(
      SystemInfo(
        rawOutput: '[OS]\nName: Fixture Linux',
        operatingSystem: 'Linux',
        buildInfo: const BuildInfo(),
        appVersion: 'unknown',
        dartVersion: '3.14.2',
        sqliteVersion: '3.50.0',
        appPath: '/opt/fixture',
        userDataPath: '/fixture/profile',
        generatedAt: DateTime(2026, 11, 10, 7, 30),
      ),
    );

    expect(
      report,
      '''============================================================
SYSTEM INFORMATION
============================================================

[OS]
Name: Fixture Linux

============================================================
[APPLICATION]
App Version         : unknown
Framework           : Flutter (Linux)
Dart SDK            : 3.14.2
Database            : SQLite 3.50.0
Engine              : Flutter Engine (revision not embedded)
App Path            : /opt/fixture
User Data           : /fixture/profile

[BUILD]
Build Time          : not set (development build)
Build SHA           : not set (development build)

============================================================
Generated at: 2026-11-10 07:30:00
============================================================
''',
    );
  });
}
