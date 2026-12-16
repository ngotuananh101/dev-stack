import 'package:dev_stack/app/providers/supervisor_bindings.dart';
import 'package:dev_stack/app/providers/tunnels_bindings.dart';
import 'package:dev_stack/app/providers/apps_bindings.dart';
import 'package:dev_stack/app/providers/cron_bindings.dart';
import 'package:dev_stack/app/providers/desktop_bindings.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/core/database/app_database_provider.dart';
import 'package:dev_stack/core/services/log_service.dart';
import 'package:dev_stack/features/apps/data/app_service_manager.dart';
import 'package:dev_stack/features/apps/data/apps_provider.dart';
import 'package:dev_stack/features/apps/data/apps_repository.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/cron/domain/cron_job.dart';
import 'package:dev_stack/features/cron/domain/cron_run.dart';
import 'package:dev_stack/features/settings/data/settings_provider.dart';
import 'package:dev_stack/features/settings/domain/app_settings.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Serves a fixed list so the production [Apps] notifier runs unchanged.
class _FakeRepository implements AppsRepository {
  _FakeRepository(this.apps);

  List<AppModel> apps;

  @override
  Future<List<AppModel>> getAll() async => apps;

  @override
  Future<void> save(AppModel app) async {}

  @override
  Future<void> setDefaultPhp(String appId) async {}

  @override
  Future<void> delete(String appId) async {}

  @override
  Future<void> updateAppListFromUrl(String url) async {}
}

/// A manager with no processes behind it. Only the methods the window seam
/// calls during shutdown and the running check are overridden.
class _FakeAppServiceManager extends AppServiceManager {
  _FakeAppServiceManager() : super(LogService(logDir: '/nonexistent'));

  final running = <String>{};
  final restarted = <String>[];
  final stopped = <String>[];

  @override
  bool isRunning(String appId) => running.contains(appId);

  @override
  Future<void> restart(AppModel app, {void Function()? onStatusChange}) async {
    restarted.add(app.appId);
    running.add(app.appId);
    onStatusChange?.call();
  }

  @override
  Future<void> stop(AppModel app) async {
    stopped.add(app.appId);
    running.remove(app.appId);
  }
}

/// Settings whose value the test can change without a database or a store.
class _FakeSettings extends Settings {
  _FakeSettings(this._settings);

  final AppSettings _settings;

  @override
  Future<AppSettings> build() => Future.value(_settings);

  void setAutoStart(bool enabled) {
    // A fresh value on purpose: Riverpod compares AsyncData by value, so
    // mutating the same instance in place would not notify the selection.
    state = AsyncData(AppSettings()..autoStartWithWindows = enabled);
  }
}

AppModel _app(String id, {bool installed = true}) => AppModel(
  appId: id,
  name: id,
  categories: const ['database'],
  isInstalled: installed,
);

Future<CronRunResult> _unusedRunner(CronJob job) async =>
    const CronRunResult(exitCode: 0, output: '');

void main() {
  late AppDatabase db;
  late _FakeRepository repository;
  late _FakeAppServiceManager manager;
  late _FakeSettings settings;

  setUp(() {
    db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
    repository = _FakeRepository([
      _app('mysql'),
      _app('redis', installed: false),
    ]);
    manager = _FakeAppServiceManager();
    settings = _FakeSettings(AppSettings());
  });

  tearDown(() => db.close());

  ProviderContainer createScope() => ProviderContainer.test(
    overrides: [
      ...supervisorOverrides(),
      ...tunnelsOverrides(
        spawn: (_, _) async => throw StateError('Unexpected tunnel spawn'),
      ),
      appDatabaseProvider.overrideWithValue(db),
      ...appsOverrides(logInfo: (_) {}),
      appsRepositoryProvider.overrideWith((ref) async => repository),
      appServiceManagerProvider.overrideWithValue(manager),
      settingsProvider.overrideWith(() => settings),
      ...cronOverrides(runner: _unusedRunner),
    ],
  );

  test('listenServices emits on app-list updates and cancels', () async {
    final scope = createScope();
    addTearDown(scope.dispose);
    await scope.read(appsProvider.future);

    final emitted = <List<String>>[];
    final cancel = scope.read(windowCommandsProvider).listenServices((list) {
      emitted.add([for (final entry in list) entry.appId]);
    });

    repository.apps = [_app('mysql'), _app('postgres')];
    await scope.read(appsProvider.notifier).refresh();
    await scope.pump();

    expect(emitted, [
      ['mysql', 'postgres'],
    ]);

    cancel();

    repository.apps = [_app('mongo')];
    await scope.read(appsProvider.notifier).refresh();
    await scope.pump();

    // The returned closure is the only thing that stops the listener; without
    // it the tray menu would keep rebuilding after the service was disposed.
    expect(emitted, [
      ['mysql', 'postgres'],
    ]);
  });

  test(
    'listenAutoStart skips the first emission but syncs a later change',
    () async {
      final scope = createScope();
      addTearDown(scope.dispose);
      await scope.read(settingsProvider.future);

      final seen = <(bool?, bool?)>[];
      final cancel = scope
          .read(windowCommandsProvider)
          .listenAutoStart(
            (previous, enabled) => seen.add((previous, enabled)),
          );

      // fireImmediately delivers the current value with a null previous, which
      // must never be mistaken for a user decision.
      expect(seen, [(null, false)]);

      settings.setAutoStart(true);
      await scope.pump();
      expect(seen, [(null, false), (false, true)]);

      cancel();

      settings.setAutoStart(false);
      await scope.pump();
      expect(seen, [(null, false), (false, true)]);
    },
  );

  test('isRunning reads the same manager the rest of the app uses', () async {
    final scope = createScope();
    addTearDown(scope.dispose);
    await scope.read(appsProvider.future);

    manager.running.add('mysql');

    expect(scope.read(windowCommandsProvider).isRunning('mysql'), isTrue);
    expect(scope.read(windowCommandsProvider).isRunning('redis'), isFalse);
  });

  test('restart and stop by appId resolve the current app', () async {
    final scope = createScope();
    addTearDown(scope.dispose);
    await scope.read(appsProvider.future);

    final commands = scope.read(windowCommandsProvider);

    await commands.restartService('mysql');
    await commands.stopService('mysql');

    expect(manager.restarted, ['mysql']);
    expect(manager.stopped, ['mysql']);

    // An id that is not in the current list is a no-op, not an error.
    await commands.restartService('missing');
    await commands.stopService('missing');
    expect(manager.restarted, ['mysql']);
    expect(manager.stopped, ['mysql']);
  });

  test('services maps the current app list to window entries', () async {
    final scope = createScope();
    addTearDown(scope.dispose);
    await scope.read(appsProvider.future);

    final entries = scope.read(windowCommandsProvider).services();

    expect(entries, isNotNull);
    expect([for (final entry in entries!) entry.appId], ['mysql', 'redis']);
    expect(entries.first.isInstalled, isTrue);
    expect(entries.last.isInstalled, isFalse);
    expect(entries.first.isService, isTrue);
  });

  test('stopAllServices and shutdown reach the bound providers', () async {
    final scope = createScope();
    addTearDown(scope.dispose);
    await scope.read(appsProvider.future);

    manager.running.add('mysql');

    final commands = scope.read(windowCommandsProvider);
    await commands.stopAllServices();
    expect(manager.stopped, ['mysql']);

    // The teardown path reaches the manager through the quiet variant, which
    // only stops services the manager reports as running.
    manager.running.add('mysql');
    await commands.shutdown();
    expect(manager.stopped, ['mysql', 'mysql']);
  });
}
