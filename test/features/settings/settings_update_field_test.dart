import 'dart:io';

import 'package:dev_stack/core/database/app_database_provider.dart';
import 'package:dev_stack/core/security/app_http_overrides.dart';
import 'package:dev_stack/features/settings/data/settings_provider.dart';
import 'package:dev_stack/features/settings/domain/app_settings.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/features/settings/data/sqlite_settings_store.dart';

void main() {
  late AppDatabase db;

  setUp(() {
    final tempDir = Directory.systemTemp.createTempSync('devstack_settings_');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
    addTearDown(db.close);
  });

  ProviderContainer createContainer() => ProviderContainer.test(
    overrides: [appDatabaseProvider.overrideWithValue(db)],
  );

  group('Settings.updateField', () {
    test('notifies listeners as soon as the value is written', () async {
      final container = createContainer();
      final initial = await container.read(settingsProvider.future);
      expect(initial.minimizeToTray, isFalse);

      final emitted = <AppSettings>[];
      container.listen(settingsProvider, (previous, next) {
        if (next.hasValue) emitted.add(next.value!);
      });

      await container
          .read(settingsProvider.notifier)
          .updateField(minimizeToTray: true);
      await container.pump();

      expect(initial.minimizeToTray, isFalse);
      expect(
        emitted,
        hasLength(1),
        reason: 'toggling a switch must notify listeners immediately',
      );
      expect(emitted.single.minimizeToTray, isTrue);
    });

    test(
      'notifies for auto-start, the other switch on the same section',
      () async {
        final container = createContainer();
        await container.read(settingsProvider.future);

        final emitted = <AppSettings>[];
        container.listen(settingsProvider, (previous, next) {
          if (next.hasValue) emitted.add(next.value!);
        });

        // The window service owns native registration; this only persists settings.
        await container
            .read(settingsProvider.notifier)
            .updateField(autoStartWithWindows: true);
        await container.pump();

        expect(emitted, hasLength(1));
        expect(emitted.single.autoStartWithWindows, isTrue);
      },
    );

    test('persists the change so a later read sees it', () async {
      final container = createContainer();
      await container.read(settingsProvider.future);

      await container
          .read(settingsProvider.notifier)
          .updateField(minimizeToTray: true);

      final row = SqliteSettingsStore(db).read();
      expect(row.minimizeToTray, isTrue);
    });

    test(
      'updates allowInsecureSsl in SQLite and syncs AppHttpOverrides',
      () async {
        addTearDown(() => AppHttpOverrides.setAllowInsecureSsl(false));
        final container = createContainer();
        final initial = await container.read(settingsProvider.future);
        expect(initial.allowInsecureSsl, isFalse);
        expect(AppHttpOverrides.allowInsecureSsl, isFalse);

        final emitted = <AppSettings>[];
        container.listen(settingsProvider, (previous, next) {
          if (next.hasValue) emitted.add(next.value!);
        });

        await container
            .read(settingsProvider.notifier)
            .updateField(allowInsecureSsl: true);
        await container.pump();

        expect(emitted, hasLength(1));
        expect(emitted.single.allowInsecureSsl, isTrue);
        expect(AppHttpOverrides.allowInsecureSsl, isTrue);

        final row = SqliteSettingsStore(db).read();
        expect(row.allowInsecureSsl, isTrue);
      },
    );
  });
}
