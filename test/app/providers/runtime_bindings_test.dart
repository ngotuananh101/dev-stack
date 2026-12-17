import 'dart:io';

import 'package:dev_stack/app/providers/apps_bindings.dart';
import 'package:dev_stack/app/providers/desktop_bindings.dart';
import 'package:dev_stack/core/config/app_config.dart';
import 'package:dev_stack/core/services/log_service.dart';
import 'package:dev_stack/app/providers/ssl_bindings.dart';
import 'package:dev_stack/core/services/ssl_preference.dart';
import 'package:dev_stack/features/apps/data/apps_provider.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/settings/presentation/providers/settings_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

final class _CertificatePreference implements SslCertificatePreference {
  bool? installed;
  void Function(bool?)? _listener;
  int subscriptions = 0;
  int removals = 0;

  @override
  bool? read() => installed;

  @override
  void Function() listen(void Function(bool?) listener) {
    subscriptions++;
    _listener = listener;
    return () {
      removals++;
      _listener = null;
    };
  }

  @override
  Future<void> write(bool installed) async {
    this.installed = installed;
    _listener?.call(installed);
  }
}

final class _Apps extends Apps {
  @override
  Future<List<AppModel>> build() async => [];

  void publishPhpPort(int port) => publishApps([
    AppModel(
      appId: 'php84',
      name: 'PHP',
      categories: const ['language'],
      groupName: 'php',
      isInstalled: true,
      isDefault: true,
    )..extraInfo = {'port': port},
  ]);
}

void main() {
  test(
    'Settings status shares the root adapter and stops observing on disposal',
    () async {
      final preference = _CertificatePreference();
      final scope = ProviderContainer.test(
        overrides: [...settingsOverrides(sslPreference: preference)],
      );
      expect(preference.subscriptions, 0);

      final ssl = scope.read(sslServiceProvider);
      final subscription = scope.listen(sslStatusProvider, (_, _) {});
      expect(preference.subscriptions, 1);
      expect(subscription.read().installed, isFalse);
      expect(ssl.isReady, isFalse);

      await preference.write(true);
      await scope.pump();
      expect(ssl.isInstalled, isTrue);
      expect(subscription.read().installed, isTrue);

      scope.dispose();
      expect(preference.removals, 1);
    },
  );

  test(
    'installer resolves SSL and the current PHP port at config time',
    () async {
      final preference = _CertificatePreference()..installed = false;
      final root = Directory.systemTemp.createTempSync('installer_binding_');
      final previousBaseDir = AppConfig.baseDir;
      AppConfig.initialize(baseDir: root.path);
      final logger = LogService(logDir: p.join(root.path, 'logs'));
      addTearDown(() async {
        await logger.info('Test finished');
        AppConfig.initialize(baseDir: previousBaseDir);
        root.deleteSync(recursive: true);
      });
      final apps = _Apps();
      final scope = ProviderContainer.test(
        overrides: [
          ...appsOverrides(allowLanAccess: () async => false),
          appsProvider.overrideWith(() => apps),
          logServiceProvider.overrideWithValue(logger),
          sslCertificatePreferenceProvider.overrideWithValue(preference),
        ],
      );
      final installer = scope.read(appInstallerServiceProvider);
      expect(preference.subscriptions, 0);
      expect(scope.read(appsProvider.exists), isFalse);
      await scope.read(appsProvider.future);

      final location = p.join(root.path, 'caddy');
      Directory(location).createSync();
      final webserver = AppModel(
        appId: 'caddy',
        name: 'Caddy',
        categories: const ['webserver'],
        groupName: 'webserver',
        isInstalled: true,
        location: location,
      );
      final config = File(p.join(location, 'Caddyfile'));
      apps.publishPhpPort(9274);
      await installer.reconfigureWebservers([webserver], (_) {});
      expect(config.readAsStringSync(), contains('127.0.0.1:9274'));

      apps.publishPhpPort(9275);
      await installer.reconfigureWebservers([webserver], (_) {});
      final updated = config.readAsStringSync();
      expect(updated, contains('127.0.0.1:9275'));
      expect(updated, isNot(contains('127.0.0.1:9274')));
      expect(preference.subscriptions, 1);
    },
  );
}
