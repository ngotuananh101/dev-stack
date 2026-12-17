import 'dart:async';
import 'dart:io';

import 'package:dev_stack/app/providers/apps_bindings.dart';
import 'package:dev_stack/core/services/log_service.dart';
import 'package:dev_stack/core/services/path_service.dart';
import 'package:dev_stack/features/apps/data/app_installer_service.dart';
import 'package:dev_stack/features/apps/data/app_service_manager.dart';
import 'package:dev_stack/features/apps/data/apps_provider.dart';
import 'package:dev_stack/features/apps/data/apps_repository.dart';
import 'package:dev_stack/features/apps/domain/app_installation.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/shared/providers/error_provider.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Holds the repository future open until the test decides its outcome.
///
/// The owner must not run any installation effect while this is pending or
/// after it fails, exactly like the predecessor awaited the repository before
/// its guard, catch blocks and side effects.
class _RepositoryGate {
  final Completer<AppsRepository> _completer = Completer<AppsRepository>();

  Future<AppsRepository> get future => _completer.future;

  bool get isPending => !_completer.isCompleted;

  void ready(AppsRepository repository) => _completer.complete(repository);

  void fail(Object error) => _completer.completeError(error);
}

class _Repository implements AppsRepository {
  _Repository(this.apps);

  final List<AppModel> apps;
  final List<String> saved = [];
  final List<String> deleted = [];

  @override
  Future<List<AppModel>> getAll() async => apps;

  @override
  Future<void> save(AppModel app) async => saved.add(app.appId);

  @override
  Future<void> setDefaultPhp(String appId) async {}

  @override
  Future<void> delete(String appId) async => deleted.add(appId);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Records every installer effect the workflow could reach.
class _RecordingInstaller extends AppInstallerService {
  _RecordingInstaller() : super(LogService());

  final List<String> installs = [];
  final List<String> deletions = [];
  final List<String> carried = [];

  @override
  Future<String> install(
    AppModel app,
    String version, {
    InstallationProgressCallback? onProgress,
    InstallationLogCallback? onLog,
    Future<ProcessResult> Function(String, List<String>)? runProcess,
    CancelToken? cancelToken,
  }) async {
    installs.add('${app.appId}@$version');
    return '/fixture/apps/${app.appId}/$version';
  }

  @override
  Future<void> delete(
    String path,
    String appId,
    String? version, {
    bool deleteData = true,
  }) async => deletions.add('$appId@$version');

  @override
  Future<bool> carryOverDataDir(
    String appId,
    String? oldVersion,
    String newVersion,
    void Function(String) logInfo,
  ) async {
    carried.add(appId);
    return false;
  }

  @override
  Future<void> rollbackCarriedDataDir(
    String appId,
    String? oldVersion,
    String newVersion,
    void Function(String) logInfo,
  ) async {}

  @override
  Future<bool> syncInterAppConfigs(
    AppModel currentApp,
    List<AppModel> allApps, {
    void Function(String)? onLog,
  }) async => true;

  @override
  Future<void> cleanupPyenv(
    String installPath,
    void Function(String) logInfo,
  ) async {}

  @override
  Future<void> cleanupSdkRuntime({
    required String appId,
    required String installPath,
    required void Function(String) logInfo,
  }) async {}

  @override
  Future<void> uninstallComposer() async {}
}

/// Records service effects without starting or stopping a real process.
class _RecordingServices extends AppServiceManager {
  _RecordingServices()
    : super(LogService(), runProcess: (exe, args) async => []);

  final List<String> calls = [];

  @override
  void syncAppState(AppModel app) {}

  @override
  bool isRunning(String appId) {
    calls.add('isRunning:$appId');
    return true;
  }

  @override
  Future<void> stop(AppModel app) async => calls.add('stop:${app.appId}');

  @override
  Future<void> forceKillPid(
    String appId,
    int pid, {
    Future<ProcessResult> Function(String, List<String>)? runProcess,
    bool? isWindows,
  }) async => calls.add('killPid:$appId:$pid');

  @override
  Future<void> forceKillByNames(
    List<String> names, {
    Future<ProcessResult> Function(String, List<String>)? runProcess,
    bool? isWindows,
  }) async => calls.add('killNames:${names.join('|')}');
}

/// Records PATH shim changes without touching the real bin directory.
class _RecordingPathService extends PathService {
  _RecordingPathService() : super(LogService());

  final List<String> calls = [];

  @override
  Future<void> addAppToPath(PathRegistrationRequest request) async =>
      calls.add('add:${request.appId}');

  @override
  Future<void> removeAppFromPath(PathRegistrationRequest request) async =>
      calls.add('remove:${request.appId}');
}

void main() {
  late _RepositoryGate gate;
  late _Repository repository;
  late _RecordingInstaller installer;
  late _RecordingServices services;
  late _RecordingPathService paths;
  late AppModel app;

  setUp(() {
    gate = _RepositoryGate();
    final location = Directory.systemTemp.createTempSync('repo_ready_').path;
    addTearDown(() {
      final directory = Directory(location);
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });
    app =
        AppModel(
            appId: 'php84',
            name: 'PHP 8.4',
            categories: const ['runtime'],
            groupName: 'php',
            versions: const ['1.0.0', '2.0.0'],
            isInstalled: true,
            installedVersion: '1.0.0',
            isAddedToPath: false,
          )
          ..status = 'installed'
          ..location = location
          ..servicePid = 4321
          ..execFile = 'php84'
          ..cliFile = 'php84cli';
    repository = _Repository([app]);
    installer = _RecordingInstaller();
    services = _RecordingServices();
    paths = _RecordingPathService();
  });

  ProviderContainer build() => ProviderContainer.test(
    // Riverpod retries a failed provider by default; the readiness gate must
    // surface the original failure immediately, as the predecessor's awaited
    // repository future did.
    retry: (_, _) => null,
    overrides: [
      ...appsOverrides(logInfo: (_) {}),
      appsRepositoryProvider.overrideWith((ref) => gate.future),
      appInstallerServiceProvider.overrideWithValue(installer),
      appServiceManagerProvider.overrideWithValue(services),
      pathServiceProvider.overrideWithValue(paths),
    ],
  );

  Future<void> settle() async {
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  void expectNoEffects(
    ProviderContainer container, {
    String expectedStatus = 'installed',
  }) {
    expect(installer.installs, isEmpty, reason: 'no download/extract ran');
    expect(installer.deletions, isEmpty, reason: 'no files were deleted');
    expect(installer.carried, isEmpty, reason: 'no data carry-over ran');
    expect(services.calls, isEmpty, reason: 'no process was touched');
    expect(paths.calls, isEmpty, reason: 'no PATH shim changed');
    expect(repository.saved, isEmpty, reason: 'nothing was persisted');
    expect(repository.deleted, isEmpty, reason: 'no metadata was deleted');
    expect(container.read(appErrorProvider), isNull, reason: 'no error banner');
    expect(app.status, expectedStatus, reason: 'the row was not mutated');
    expect(app.installProgress, isNull);
    expect(app.installStatus, isNull);
  }

  group('repository readiness gates every installation effect', () {
    test('install waits for the repository before touching anything', () async {
      final container = build();
      addTearDown(container.dispose);
      app
        ..isInstalled = false
        ..installedVersion = null
        ..location = null
        ..status = 'not_installed';
      final notifier = container.read(appsProvider.notifier);

      final operation = notifier.toggleInstallation(app, version: '2.0.0');
      await settle();

      expect(gate.isPending, isTrue);
      expectNoEffects(container, expectedStatus: 'not_installed');
      expect(app.isInstalled, isFalse);

      final error = Exception('repository unavailable');
      gate.fail(error);

      // The original exception identity reaches the caller.
      await expectLater(operation, throwsA(same(error)));
      await settle();
      expectNoEffects(container, expectedStatus: 'not_installed');
      expect(app.isInstalled, isFalse);
    });

    test(
      'an update waits for the repository before stopping the service',
      () async {
        final container = build();
        addTearDown(container.dispose);
        final notifier = container.read(appsProvider.notifier);

        final operation = notifier.toggleInstallation(app, version: '2.0.0');
        await settle();

        expect(gate.isPending, isTrue);
        expectNoEffects(container);

        gate.fail(Exception('repository unavailable'));
        await expectLater(operation, throwsA(isA<Exception>()));
        await settle();
        expectNoEffects(container);
        expect(app.installedVersion, '1.0.0');
      },
    );

    test('direct uninstall waits before deleting files or metadata', () async {
      final container = build();
      addTearDown(container.dispose);
      final notifier = container.read(appsProvider.notifier);

      final operation = notifier.uninstall(app);
      await settle();

      expect(gate.isPending, isTrue);
      expectNoEffects(container);

      final error = Exception('repository unavailable');
      gate.fail(error);
      await expectLater(operation, throwsA(same(error)));
      await settle();
      expectNoEffects(container);
      expect(Directory(app.location!).existsSync(), isTrue);
    });

    test('a failed repository future reaches the caller unchanged', () async {
      final container = build();
      addTearDown(container.dispose);
      final error = StateError('db not ready');
      gate.fail(error);
      final notifier = container.read(appsProvider.notifier);

      await expectLater(
        notifier.toggleInstallation(app, version: '2.0.0'),
        throwsA(same(error)),
      );
      await expectLater(notifier.uninstall(app), throwsA(same(error)));
      await settle();
      expectNoEffects(container);
    });

    test(
      'once the repository is ready the original handling continues',
      () async {
        final container = build();
        addTearDown(container.dispose);
        gate.ready(repository);
        final notifier = container.read(appsProvider.notifier);
        await container.read(appsProvider.future);

        await notifier.toggleInstallation(app, version: '2.0.0');

        expect(installer.installs, ['php84@2.0.0']);
        expect(repository.saved, ['php84']);
        expect(app.installedVersion, '2.0.0');
        expect(container.read(appErrorProvider), isNull);
      },
    );
  });
}
