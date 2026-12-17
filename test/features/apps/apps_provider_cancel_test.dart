import 'dart:async';
import 'dart:io';

import 'package:dev_stack/app/providers/apps_bindings.dart';
import 'package:dev_stack/core/services/log_service.dart';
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

/// In-memory repository so the notifier can load/save without a database.
class _FakeRepository implements AppsRepository {
  final List<AppModel> apps;
  final List<String> savedVersions = [];

  _FakeRepository(this.apps);

  @override
  Future<List<AppModel>> getAll() async => apps;

  @override
  Future<void> save(AppModel app) async {
    savedVersions.add(app.installedVersion ?? '');
  }

  @override
  Future<void> setDefaultPhp(String appId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Installer whose [install] reports one progress step, then blocks until the
/// bridged Dio cancel token fires and throws [InstallationCancelledException].
///
/// This is the real migrated call path: the owner reads the data-layer workflow
/// provider, whose adapter bridges the shared cooperative token the owner's
/// registry holds to the Dio token this installer receives.
class _BlockingInstaller extends AppInstallerService {
  _BlockingInstaller() : super(LogService());

  final List<String> requestedVersions = [];
  final Completer<void> started = Completer<void>();

  @override
  Future<String> install(
    AppModel app,
    String version, {
    InstallationProgressCallback? onProgress,
    InstallationLogCallback? onLog,
    Future<ProcessResult> Function(String, List<String>)? runProcess,
    CancelToken? cancelToken,
  }) async {
    requestedVersions.add(version);
    onLog?.call('Downloading $version...');
    onProgress?.call(0.1, 'Downloading...');
    if (!started.isCompleted) started.complete();

    final cancelled = Completer<void>();
    cancelToken?.whenCancel.then((_) {
      if (!cancelled.isCompleted) cancelled.complete();
    });
    await cancelled.future;
    throw InstallationCancelledException();
  }
}

/// Completes instantly and records the last install path and version.
class _SucceedingInstaller extends AppInstallerService {
  _SucceedingInstaller() : super(LogService());

  final List<String> requestedVersions = [];
  bool synced = false;

  @override
  Future<String> install(
    AppModel app,
    String version, {
    InstallationProgressCallback? onProgress,
    InstallationLogCallback? onLog,
    Future<ProcessResult> Function(String, List<String>)? runProcess,
    CancelToken? cancelToken,
  }) async {
    requestedVersions.add(version);
    onProgress?.call(1.0, 'Finalizing...');
    return '/fixture/apps/${app.appId}/$version';
  }

  @override
  Future<bool> syncInterAppConfigs(
    AppModel currentApp,
    List<AppModel> allApps, {
    void Function(String)? onLog,
  }) async {
    synced = true;
    return true;
  }
}

void main() {
  late AppModel app;
  late ProviderContainer container;

  setUp(() {
    app = AppModel(
      appId: 'testapp',
      name: 'Test App',
      categories: const ['tools'],
      versions: const ['latest', '1.0.0', '2.0.0'],
    );

    container = ProviderContainer.test(
      overrides: [
        ...appsOverrides(logInfo: (_) {}),
        appsRepositoryProvider.overrideWith(
          (ref) async => _FakeRepository([app]),
        ),
        appInstallerServiceProvider.overrideWithValue(_BlockingInstaller()),
        appServiceManagerProvider.overrideWithValue(
          AppServiceManager(LogService()),
        ),
      ],
    );
  });

  tearDown(() => container.dispose());

  test(
    'cancelInstall aborts an in-flight install and resets the app',
    () async {
      final notifier = container.read(appsProvider.notifier);
      // Kick off the install; it blocks inside the fake installer.
      final installFuture = notifier.toggleInstallation(app, version: '1.0.0');
      await Future<void>.delayed(Duration.zero);

      expect(app.status, 'installing');
      expect(app.installLogs, contains('Downloading 1.0.0...'));

      final cancelled = notifier.cancelInstall('testapp');
      expect(cancelled, isTrue);

      await installFuture;

      expect(app.status, 'not_installed');
      expect(app.installProgress, isNull);
      expect(app.installStatus, isNull);
      expect(app.isInstalled, isFalse);
      expect(app.installLogs, contains('Installation cancelled.'));
      // A deliberate stop never surfaces an error banner.
      expect(container.read(appErrorProvider), isNull);
    },
  );

  test(
    'explicit version intent reaches the installer without mutating the row',
    () async {
      final installer = _SucceedingInstaller();
      container.dispose();
      container = ProviderContainer.test(
        overrides: [
          ...appsOverrides(logInfo: (_) {}),
          appsRepositoryProvider.overrideWith(
            (ref) async => _FakeRepository([app]),
          ),
          appInstallerServiceProvider.overrideWithValue(installer),
          appServiceManagerProvider.overrideWithValue(
            AppServiceManager(LogService()),
          ),
        ],
      );

      await container
          .read(appsProvider.notifier)
          .toggleInstallation(app, version: '2.0.0');

      expect(installer.requestedVersions, ['2.0.0']);
      expect(app.installedVersion, '2.0.0');
      expect(app.location, '/fixture/apps/testapp/2.0.0');
      expect(app.isInstalled, isTrue);
      expect(installer.synced, isTrue);
      // The intent travelled with the call; nothing wrote the shared row.
      expect(app.selectedVersion, isNull);
    },
  );

  test('cancelInstall returns false when nothing is installing', () {
    final notifier = container.read(appsProvider.notifier);
    expect(notifier.cancelInstall('testapp'), isFalse);
  });
}
