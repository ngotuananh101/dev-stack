import 'package:dev_stack/app/providers/apps_bindings.dart';
import 'package:dev_stack/features/apps/data/app_installer_service.dart';
import 'package:dev_stack/features/settings/data/settings_provider.dart';
import 'package:dev_stack/features/settings/domain/app_settings.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// A settings notifier whose stored row is scripted, with no database.
class _Settings extends Settings {
  _Settings(this.value);

  final AppSettings value;

  @override
  Future<AppSettings> build() async => value;
}

/// A settings notifier whose read fails, as a broken store would.
class _FailingSettings extends Settings {
  @override
  Future<AppSettings> build() async => throw StateError('settings unavailable');
}

void main() {
  test('a missing LAN binding fails instead of assuming a network policy', () {
    final container = ProviderContainer.test();
    expect(
      () => container.read(appInstallerLanAccessProvider),
      throwsA(predicate((error) => error.toString().contains('appsOverrides'))),
    );
  });
  test(
    'the composition binds the LAN reader over the stored setting, lazily',
    () async {
      final settings = AppSettings()..allowLanAccess = true;
      final container = ProviderContainer.test(
        overrides: [
          ...appsOverrides(logInfo: (_) {}),
          settingsProvider.overrideWith(() => _Settings(settings)),
        ],
      );
      addTearDown(container.dispose);

      // Mounting the overrides binds the closure; it reads nothing until the
      // installer asks (webserver config sync or PostgreSQL first run).
      final reader = container.read(appInstallerLanAccessProvider);
      expect(await reader(), isTrue);

      settings.allowLanAccess = false;
      expect(await reader(), isFalse);
    },
  );

  test('a failed settings read propagates out of the bound reader', () async {
    final container = ProviderContainer.test(
      overrides: [
        ...appsOverrides(logInfo: (_) {}),
        settingsProvider.overrideWith(_FailingSettings.new),
      ],
    );
    addTearDown(container.dispose);

    final reader = container.read(appInstallerLanAccessProvider);

    // The webserver branch relies on this propagation; the PostgreSQL branch
    // catches it and falls back to local-only (see
    // resolvePostgresqlLanAccess tests).
    await expectLater(reader(), throwsA(isA<StateError>()));
  });

  test('a caller-supplied reader replaces the settings one', () async {
    var calls = 0;
    final container = ProviderContainer.test(
      overrides: [
        ...appsOverrides(
          logInfo: (_) {},
          allowLanAccess: () async {
            calls++;
            return true;
          },
        ),
      ],
    );
    addTearDown(container.dispose);

    final reader = container.read(appInstallerLanAccessProvider);
    expect(await reader(), isTrue);
    expect(calls, 1);
  });
}
