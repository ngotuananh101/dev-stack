import 'package:dev_stack/core/config/app_config.dart';
import 'package:dev_stack/core/services/log_service.dart';
import 'package:dev_stack/features/apps/data/app_installer_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../helpers/test_ref.dart';

void main() {
  final logs = <String>[];

  AppInstallerService service(Future<bool> Function()? reader) =>
      AppInstallerService(
        LogService(logDir: p.join(AppConfig.dataDir, 'logs')),
        testRef(),
        allowLanAccess: reader,
      );

  setUp(logs.clear);

  test('a failing read falls back to local-only and logs the reason', () async {
    final resolved = await service(
      () async => throw StateError('settings unavailable'),
    ).resolvePostgresqlLanAccess(logs.add);

    expect(resolved, isFalse);
    expect(
      logs,
      contains(
        'Could not read LAN access setting: '
        'Bad state: settings unavailable',
      ),
    );
  });

  test('a successful read is used verbatim', () async {
    final resolved = await service(
      () async => true,
    ).resolvePostgresqlLanAccess(logs.add);

    expect(resolved, isTrue);
    expect(logs, isEmpty);
  });

  test('no bound reader means local-only', () async {
    final resolved = await service(null).resolvePostgresqlLanAccess(logs.add);

    expect(resolved, isFalse);
    expect(logs, isEmpty);
  });
}
