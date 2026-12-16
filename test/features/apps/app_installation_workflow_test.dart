import 'package:dev_stack/features/apps/application/app_installation_workflow.dart';
import 'package:dev_stack/features/apps/domain/app_installation.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/shared/utils/batch_models.dart';
import 'package:flutter_test/flutter_test.dart';

/// Ordered-effect fakes for the extracted installation workflow.
///
/// Every port records into one `events` list so a test can assert the exact
/// call order the workflow produced, and the installer can be scripted to fail,
/// cancel after progress or succeed.
void main() {
  late List<String> events;
  late _Store store;
  late _Installer installer;
  late _Services services;
  late _Path path;
  late _Files files;
  late _Environment environment;
  late _Log log;
  late _Clock clock;
  late _Observer observer;
  late _Registry registry;
  late AppInstallationWorkflow workflow;

  AppModel app({
    String appId = 'php84',
    String? groupName = 'php',
    bool installed = false,
    bool addedToPath = false,
    bool addPathAfterInstall = false,
    List<String> apps = const ['php84'],
  }) {
    final model = AppModel(
      appId: appId,
      name: appId,
      categories: const ['runtime'],
      groupName: groupName,
      versions: const ['1.0.0', '2.0.0'],
      isInstalled: installed,
      installedVersion: installed ? '1.0.0' : null,
      location: installed ? '/old/$appId' : null,
      isAddedToPath: addedToPath,
      addPathAfterInstall: addPathAfterInstall,
      execFilePath: installed ? '/old/$appId/bin/$appId' : null,
      cliFilePath: installed ? '/old/$appId/bin/${appId}cli' : '/new/$appId/bin/${appId}cli',
    );
    model.servicePid = installed ? 4321 : null;
    model.execFile = appId;
    model.cliFile = '${appId}cli';
    model.isDefault = installed;
    model.installedAt = installed ? DateTime(2026) : null;
    return model;
  }

  setUp(() {
    events = [];
    store = _Store(events);
    installer = _Installer(events);
    services = _Services(events);
    path = _Path(events);
    files = _Files(events);
    environment = _Environment(events);
    log = _Log(events);
    clock = _Clock(events);
    observer = _Observer(events, <AppModel>[]);
    registry = _Registry(events);
    workflow = AppInstallationWorkflow(
      store: store,
      installer: installer,
      services: services,
      path: path,
      files: files,
      environment: environment,
      log: log,
      clock: clock,
      changeDefaultPhp: (appId) async => events.add('defaultPhp:$appId'),
      togglePath: (target) async => events.add('togglePath:${target.appId}'),
    );
  });

  group('first install', () {
    test('runs metadata, first-PHP default, config and PATH in order', () async {
      final model = app(addedToPath: false, addPathAfterInstall: true);
      observer.apps = [model];

      await workflow.run(
        model,
        version: '2.0.0',
        observer: observer,
        registry: registry,
      );

      expect(events, [
        'publish:force',
        'register:php84',
        'install:php84@2.0.0',
        'publish:force',
        'publish:throttled',
        'publish:force',
        'publish:throttled',
        'unregister:php84',
        'save:php84@2.0.0',
        'defaultPhp:php84',
        'sync:php84',
        'togglePath:php84',
        'publish:force',
        'publish:force',
      ]);
      expect(model.status, 'installed');
      expect(model.installedVersion, '2.0.0');
      expect(model.isDefault, isTrue);
      expect(model.installProgress, isNull);
    });

    test('persists metadata before any other post-install effect', () async {
      final model = app(addPathAfterInstall: true);
      observer.apps = [model];

      await workflow.run(
        model,
        version: '1.0.0',
        observer: observer,
        registry: registry,
      );

      expect(
        events.indexOf('save:php84@1.0.0'),
        lessThan(events.indexOf('sync:php84')),
      );
      expect(
        events.indexOf('save:php84@1.0.0'),
        lessThan(events.indexOf('togglePath:php84')),
      );
    });

    test('phpMyAdmin requires an installed webserver, with the exact error', () async {
      final model = app(appId: 'phpMyAdmin', groupName: null);
      observer.apps = [model];

      await workflow.run(
        model,
        version: '5.2.1',
        observer: observer,
        registry: registry,
      );

      expect(observer.errors, [
        'Exception: Please install Nginx, Apache, or Caddy first.',
      ]);
      expect(model.installLogs, [
        'Error: Please install Nginx, Apache, or Caddy first.',
      ]);
      expect(events, isNot(contains('install:phpMyAdmin@5.2.1')));
      expect(model.status, isNot('installed'));
    });

    test('phpMyAdmin requires an installed PHP after the webserver check', () async {
      final model = app(appId: 'phpMyAdmin', groupName: null);
      observer.apps = [
        AppModel(
          appId: 'nginx',
          name: 'Nginx',
          categories: const ['webserver'],
          isInstalled: true,
        ),
      ];

      await workflow.run(
        model,
        version: '5.2.1',
        observer: observer,
        registry: registry,
      );

      expect(observer.errors, [
        'Exception: Please install at least one PHP version first.',
      ]);
      expect(events, isNot(contains('install:phpMyAdmin@5.2.1')));
    });

    test('cancellation after progress resets silently without an error', () async {
      final model = app();
      observer.apps = [model];
      installer.cancelAfterProgress = true;

      await workflow.run(
        model,
        version: '1.0.0',
        observer: observer,
        registry: registry,
      );

      expect(events, contains('install:cancelled'));
      expect(observer.errors, isEmpty);
      expect(model.status, 'not_installed');
      expect(model.isInstalled, isFalse);
      expect(model.installProgress, isNull);
      expect(model.installLogs, contains('Installation cancelled.'));
      expect(events.where((e) => e.startsWith('save:')), isEmpty);
    });

    test('a failure before the metadata save reports and never persists', () async {
      final model = app();
      observer.apps = [model];
      installer.failInstall = Exception('checksum mismatch');

      await workflow.run(
        model,
        version: '1.0.0',
        observer: observer,
        registry: registry,
      );

      expect(observer.errors, ['Exception: checksum mismatch']);
      expect(model.status, 'not_installed');
      expect(model.installProgress, isNull);
      expect(events.where((e) => e.startsWith('save:')), isEmpty);
      expect(events, contains('logError:Installation failed: Exception: checksum mismatch'));
      expect(events, contains('unregister:php84'));
    });

    test('phase changes force a publication while progress stays throttled', () async {
      final model = app();
      observer.apps = [model];

      await workflow.run(
        model,
        version: '1.0.0',
        observer: observer,
        registry: registry,
      );

      // The fake installer emits: started status, same status, new status.
      expect(installer.progressStatuses, ['Selecting...', 'Selecting...', 'Extracting...']);
      expect(observer.publishes, [
        true, // forced before install
        true, // first status change
        false, // same status
        true, // new status
        false, // ordinary log line
        true, // first-install completion
        true, // workflow final publication
      ]);
    });
  });

  group('update', () {
    AppModel updateFixture() {
      final model = app(installed: true, addedToPath: true);
      model.selectedVersion = '2.0.0';
      return model;
    }

    test('stops the recorded service and commits before deleting old binaries', () async {
      final model = updateFixture();
      observer.apps = [model];
      services.running = true;

      await workflow.run(
        model,
        version: '2.0.0',
        observer: observer,
        registry: registry,
      );

      expect(events, [
        'publish:force',
        'isRunning:php84',
        'logInfo:Stopping service before update: php84',
        'stop:php84',
        'forceKillPid:php84:4321',
        'delay:1s',
        'carry:php84:1.0.0:2.0.0',
        'register:php84',
        'install:php84@2.0.0',
        'publish:throttled',
        'publish:throttled',
        'publish:throttled',
        'publish:throttled',
        'unregister:php84',
        'removePath:php84',
        'addPath:php84',
        'save:php84@2.0.0',
        'delete:/old/php84:php84:1.0.0:deleteData=false',
        'sync:php84',
        'deleteDir:/data/php84-1.0.0',
        'publish:force',
        'publish:force',
      ]);
      expect(
        events.indexOf('save:php84@2.0.0'),
        lessThan(events.indexOf('delete:/old/php84:php84:1.0.0:deleteData=false')),
        reason: 'new metadata is persisted before the old binaries are removed',
      );
      expect(model.installedVersion, '2.0.0');
      expect(model.location, '/fixture/apps/php84/2.0.0');
      // The workflow consumed the picker selection it was given.
      expect(model.selectedVersion, isNull);
      expect(model.isAddedToPath, isTrue);
      expect(
        model.installLogs,
        contains('Removed orphaned data directory for 1.0.0: /data/php84-1.0.0'),
      );
    });

    test('a failed metadata save keeps the old install and rolls data back', () async {
      final model = updateFixture();
      observer.apps = [model];
      store.failSave = Exception('disk full');

      await workflow.run(
        model,
        version: '2.0.0',
        observer: observer,
        registry: registry,
      );

      // The write failed, so the old binaries must never be deleted.
      expect(
        events.where((e) => e.startsWith('delete:/old/php84')),
        isEmpty,
        reason: 'a failed metadata save never deletes the old install',
      );
      expect(events, contains('rollback:php84:1.0.0:2.0.0'));
      expect(events, contains('logError:Update failed: Exception: disk full'));
      expect(observer.errors, ['Exception: disk full']);
      expect(model.status, 'installed');
      expect(model.installedVersion, '1.0.0');
      expect(model.location, '/old/php84');
      expect(model.execFilePath, '/old/php84/bin/php84');
      expect(model.cliFilePath, '/old/php84/bin/php84cli');
      expect(model.selectedVersion, isNull);
    });

    test('cancelling an update rolls the data back and stays silent', () async {
      final model = updateFixture();
      observer.apps = [model];
      installer.cancelAfterProgress = true;

      await workflow.run(
        model,
        version: '2.0.0',
        observer: observer,
        registry: registry,
      );

      expect(events, contains('rollback:php84:1.0.0:2.0.0'));
      expect(observer.errors, isEmpty);
      expect(model.status, 'installed');
      expect(model.installedVersion, '1.0.0');
      expect(model.location, '/old/php84');
      expect(model.execFilePath, '/old/php84/bin/php84');
      expect(model.cliFilePath, '/old/php84/bin/php84cli');
      expect(model.selectedVersion, isNull);
      // Installed + non-empty logs is the modal's completion screen.
      expect(model.installLogs, isEmpty);
    });

    test('a rollback failure is appended to the reported error', () async {
      final model = updateFixture();
      observer.apps = [model];
      store.failSave = Exception('disk full');
      installer.failRollback = Exception('cannot move');

      await workflow.run(
        model,
        version: '2.0.0',
        observer: observer,
        registry: registry,
      );

      expect(observer.errors, [
        'Exception: disk full\n\nData rollback also failed: Exception: cannot move',
      ]);
      expect(
        events,
        contains(
          'logError:Data rollback failed after a failed update: '
          'Exception: cannot move',
        ),
      );
      // The app still points at the old install that remains on disk.
      expect(model.installedVersion, '1.0.0');
      expect(model.location, '/old/php84');
    });

    test('the Windows-only image-name cleanup is retained', () async {
      final model = app(installed: true);
      observer.apps = [model];
      environment.isWindows = true;

      await workflow.run(
        model,
        version: null,
        observer: observer,
        registry: registry,
      );

      expect(events, contains('forceKillByNames:php84|php84cli'));
    });

    test('pyenv cleanup and the last-PHP Composer removal stay in order', () async {
      final model = app(appId: 'pyenv', groupName: null, installed: true);
      model.cliFile = 'pyenv';
      observer.apps = [model];

      await workflow.run(
        model,
        version: null,
        observer: observer,
        registry: registry,
      );

      expect(
        events.indexOf('cleanupPyenv:/old/pyenv'),
        lessThan(events.indexOf('delete:/old/pyenv:pyenv:1.0.0:deleteData=true')),
      );
    });
  });

  group('guard', () {
    test('an installing row is ignored so one operation runs at a time', () async {
      final model = app();
      model.status = 'installing';
      observer.apps = [model];

      await workflow.run(
        model,
        version: '1.0.0',
        observer: observer,
        registry: registry,
      );

      // Nothing ran: no publish, no registry entry, no effect.
      expect(events, isEmpty);
    });
  });
}

class _Store implements AppInstallationStore {
  _Store(this.events);

  final List<String> events;
  Object? failSave;
  Object? failReady;

  @override
  Future<void> ready() async {
    final error = failReady;
    if (error != null) throw error;
  }

  @override
  Future<void> save(AppModel app) async {
    final error = failSave;
    if (error != null) throw error;
    events.add('save:${app.appId}@${app.installedVersion}');
  }

  @override
  Future<void> setDefaultPhp(String appId) async =>
      events.add('defaultPhp:$appId');

  @override
  Future<void> delete(String appId) async => events.add('deleteMetadata:$appId');
}

class _Installer implements AppInstallationInstaller {
  _Installer(this.events);

  final List<String> events;
  final List<String> progressStatuses = [];
  bool cancelAfterProgress = false;
  Object? failInstall;
  Object? failRollback;

  @override
  Future<String> install(
    AppModel app,
    String version, {
    InstallationProgressCallback? onProgress,
    InstallationLogCallback? onLog,
    CancelToken? cancelToken,
  }) async {
    if (cancelAfterProgress) {
      onProgress?.call(0.3, 'Downloading...');
      onLog?.call('Downloading $version...');
      events.add('install:cancelled');
      throw InstallationCancelledException();
    }
    final error = failInstall;
    if (error != null) {
      events.add('install:failed');
      throw error;
    }
    events.add('install:${app.appId}@$version');
    for (final status in ['Selecting...', 'Selecting...', 'Extracting...']) {
      progressStatuses.add(status);
      onProgress?.call(0.5, status);
    }
    onLog?.call('Finished $version');
    return '/fixture/apps/${app.appId}/$version';
  }

  @override
  Future<void> delete(
    String path,
    String appId,
    String? version, {
    bool deleteData = true,
  }) async => events.add('delete:$path:$appId:$version:deleteData=$deleteData');

  @override
  Future<bool> carryOverDataDir(
    String appId,
    String? oldVersion,
    String newVersion,
    void Function(String) logInfo,
  ) async {
    events.add('carry:$appId:$oldVersion:$newVersion');
    return true;
  }

  @override
  Future<void> rollbackCarriedDataDir(
    String appId,
    String? oldVersion,
    String newVersion,
    void Function(String) logInfo,
  ) async {
    final error = failRollback;
    if (error != null) throw error;
    events.add('rollback:$appId:$oldVersion:$newVersion');
  }

  @override
  Future<bool> syncInterAppConfigs(
    AppModel currentApp,
    List<AppModel> allApps, {
    void Function(String)? onLog,
  }) async {
    events.add('sync:${currentApp.appId}');
    return true;
  }

  @override
  Future<void> cleanupPyenv(String installPath, void Function(String) logInfo) async =>
      events.add('cleanupPyenv:$installPath');

  @override
  Future<void> cleanupSdkRuntime({
    required String appId,
    required String installPath,
    required void Function(String) logInfo,
  }) async => events.add('cleanupSdk:$appId:$installPath');

  @override
  Future<void> uninstallComposer() async => events.add('uninstallComposer');
}

class _Services implements AppInstallationServices {
  _Services(this.events);

  final List<String> events;
  bool running = false;

  @override
  bool isRunning(String appId) {
    events.add('isRunning:$appId');
    return running;
  }

  @override
  Future<void> stop(AppModel app) async => events.add('stop:${app.appId}');

  @override
  Future<void> forceKillPid(String appId, int pid) async =>
      events.add('forceKillPid:$appId:$pid');

  @override
  Future<void> forceKillByNames(List<String> names) async =>
      events.add('forceKillByNames:${names.join('|')}');
}

class _Path implements AppInstallationPath {
  _Path(this.events);

  final List<String> events;

  @override
  Future<void> addAppToPath(AppPathRegistration request) async =>
      events.add('addPath:${request.appId}');

  @override
  Future<void> removeAppFromPath(AppPathRegistration request) async =>
      events.add('removePath:${request.appId}');
}

class _Files implements AppInstallationFiles {
  _Files(this.events);

  final List<String> events;

  @override
  bool directoryExists(String path) => true;

  @override
  Future<void> deleteDirectory(String path) async =>
      events.add('deleteDir:$path');

  @override
  String? versionedDataDirPath(String appId, String version) =>
      '/data/$appId-$version';
}

class _Environment implements AppInstallationEnvironment {
  _Environment(this.events);

  final List<String> events;
  @override
  bool isWindows = false;
}

class _Log implements AppInstallationLogSink {
  _Log(this.events);

  final List<String> events;

  @override
  void info(String message) => events.add('logInfo:$message');

  @override
  void error(String message) => events.add('logError:$message');
}

class _Observer implements AppInstallationObserver {
  _Observer(this.events, this.apps);

  final List<String> events;
  List<AppModel> apps;
  final List<bool> publishes = [];
  final List<String> errors = [];

  @override
  List<AppModel> currentApps() => apps;

  @override
  void publish({bool force = false}) {
    publishes.add(force);
    events.add('publish:${force ? 'force' : 'throttled'}');
  }

  @override
  void reportError(String message) => errors.add(message);
}

class _Registry implements AppInstallationRegistry {
  _Registry(this.events);

  final List<String> events;

  @override
  void register(String appId, CancelToken token) =>
      events.add('register:$appId');

  @override
  void unregister(String appId) => events.add('unregister:$appId');
}

class _Clock implements AppInstallationClock {
  _Clock(this.events);

  final List<String> events;

  @override
  DateTime now() => DateTime(2026, 12, 14);

  @override
  Future<void> delay(Duration duration) async =>
      events.add('delay:${duration.inSeconds}s');
}
