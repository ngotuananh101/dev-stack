import 'dart:io';

import 'package:dev_stack/core/config/app_config.dart';
import 'package:dev_stack/core/services/log_service.dart';
import 'package:dev_stack/core/services/ssl_bindings.dart';
import 'package:dev_stack/core/services/ssl_preference.dart';
import 'package:dev_stack/features/apps/data/app_installer_service.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../helpers/test_ref.dart';

/// No certificate installed, so the config path stays the non-SSL one.
final class _NoCertificate implements SslCertificatePreference {
  @override
  bool? read() => false;

  @override
  void Function() listen(void Function(bool? installed) listener) => () {};

  @override
  Future<void> write(bool installed) async {}
}

/// Reconfigures one installed webserver from a scripted LAN reader.
///
/// This is the same `_configureWebserver` path the installer runs after
/// unpacking a bundle and the Settings page triggers when the LAN policy
/// changes; it touches no process.
Future<void> _reconfigure({
  required Future<bool> Function()? allowLanAccess,
  required void Function(String) logInfo,
}) async {
  // A real Ref over the SSL preference slot only: the webserver config path
  // reads it, and no certificate is installed here.
  final scope = ProviderContainer.test(
    overrides: [
      sslCertificatePreferenceProvider.overrideWithValue(_NoCertificate()),
    ],
  );
  addTearDown(scope.dispose);
  final service = AppInstallerService(
    LogService(logDir: p.join(AppConfig.dataDir, 'logs')),
    testRef(scope),
    allowLanAccess: allowLanAccess,
  );
  final webserver = AppModel(
    appId: 'nginx',
    name: 'Nginx',
    categories: const ['webserver'],
    groupName: 'webserver',
    isInstalled: true,
    location: p.join(AppConfig.appsDir, 'nginx'),
  );
  await service.reconfigureWebservers([webserver], logInfo);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late String previousBaseDir;

  setUp(() {
    root = Directory.systemTemp.createTempSync('installer_lan_');
    previousBaseDir = AppConfig.baseDir;
    AppConfig.initialize(baseDir: root.path);
  });

  tearDown(() {
    AppConfig.initialize(baseDir: previousBaseDir);
    root.deleteSync(recursive: true);
  });

  test('webserver config uses the LAN policy when the read succeeds', () async {
    final logs = <String>[];
    await _reconfigure(allowLanAccess: () async => true, logInfo: logs.add);

    final nginxConf = File(
      p.join(AppConfig.appsDir, 'nginx', 'conf', 'nginx.conf'),
    );
    expect(nginxConf.readAsStringSync(), contains('0.0.0.0'));
  });

  test('webserver config falls back to localhost when no reader is bound', () async {
    await _reconfigure(allowLanAccess: null, logInfo: (_) {});

    final nginxConf = File(
      p.join(AppConfig.appsDir, 'nginx', 'conf', 'nginx.conf'),
    );
    expect(nginxConf.readAsStringSync(), contains('127.0.0.1'));
  });

  test('a failing webserver read propagates instead of guessing', () async {
    await expectLater(
      () => _reconfigure(
        allowLanAccess: () async => throw StateError('settings unavailable'),
        logInfo: (_) {},
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'settings unavailable',
        ),
      ),
    );
  });
}
