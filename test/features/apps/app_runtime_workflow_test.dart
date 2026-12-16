import 'package:dev_stack/features/apps/application/app_runtime_workflow.dart';
import 'package:dev_stack/features/apps/domain/app_installation.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/apps/domain/app_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// Ordered-effect fakes for the extracted runtime workflow.
///
/// Every port records into one `events` list so a test can assert the exact
/// call order the workflow produced, script failures and observe whether the
/// owner was published through or stopped at.
void main() {
  late List<String> events;
  late _Services services;
  late _Config config;
  late _Store store;
  late _Path path;
  late _Files files;
  late _Executables executables;
  late _DashboardConfig dashboardConfig;
  late _DashboardLauncher dashboardLauncher;
  late _Log log;
  late _Observer observer;
  late AppRuntimeWorkflow workflow;

  AppModel app({
    String appId = 'nginx',
    List<String> categories = const ['webserver'],
    bool installed = true,
    bool autoStart = false,
    String? execFilePath = '/fixture/App',
    String? cliFilePath = '/fixture/bin/app',
    bool addedToPath = false,
  }) {
    final model = AppModel(
      appId: appId,
      name: appId,
      categories: categories,
      isInstalled: installed,
      execFilePath: execFilePath,
      cliFilePath: cliFilePath,
      isAddedToPath: addedToPath,
    );
    model.autoStartService = autoStart;
    return model;
  }

  setUp(() {
    events = [];
    services = _Services(events);
    config = _Config(events);
    store = _Store(events);
    path = _Path(events);
    files = _Files(events);
    executables = _Executables(events);
    dashboardConfig = _DashboardConfig(events);
    dashboardLauncher = _DashboardLauncher(events);
    log = _Log(events);
    observer = _Observer(events, <AppModel>[]);
    workflow = AppRuntimeWorkflow(
      services: services,
      config: config,
      store: store,
      path: path,
      files: files,
      executables: executables,
      dashboardConfig: dashboardConfig,
      dashboardLauncher: dashboardLauncher,
      log: log,
    );
  });

  /// True when some recorded event starts with [prefix].
  bool saw(String prefix) => events.any((event) => event.startsWith(prefix));

  group('start', () {
    test('a stopped webserver syncs config before starting', () async {
      final nginx = app();
      observer.apps = [nginx];

      await workflow.startService(nginx, observer);

      expect(events, [
        'store.ready',
        'isRunning:nginx',
        'sync:nginx',
        'start:nginx',
        'save:nginx',
        'publish:force',
      ]);
      expect(nginx.autoStartService, isTrue);
    });

    test(
      'a running webserver with changed config restarts, not starts',
      () async {
        final nginx = app(autoStart: true);
        observer.apps = [nginx];
        services.running.add('nginx');
        config.changed = true;

        await workflow.startService(nginx, observer);

        expect(events, [
          'store.ready',
          'isRunning:nginx',
          'sync:nginx',
          'restart:nginx',
          'save:nginx',
          'publish:force',
        ]);
        expect(events, isNot(contains('start:nginx')));
      },
    );

    test(
      'a running webserver with unchanged config does not restart',
      () async {
        final nginx = app();
        observer.apps = [nginx];
        services.running.add('nginx');
        config.changed = false;

        await workflow.startService(nginx, observer);

        expect(events, contains('start:nginx'));
        expect(events, isNot(contains('restart:nginx')));
      },
    );

    test('a non-webserver app starts without a config sync', () async {
      final redis = app(appId: 'redis', categories: const ['database']);
      observer.apps = [redis];

      await workflow.startService(redis, observer);

      expect(events, [
        'store.ready',
        'isRunning:redis',
        'start:redis',
        'save:redis',
        'publish:force',
      ]);
      expect(events.any((e) => e.startsWith('sync:')), isFalse);
    });

    test(
      'the auto-start flag is persisted only after a successful start',
      () async {
        final nginx = app(autoStart: false);
        observer.apps = [nginx];
        services.startError = Exception('spawn failed');

        await workflow.startService(nginx, observer);

        expect(nginx.autoStartService, isFalse);
        expect(events.take(4), [
          'store.ready',
          'isRunning:nginx',
          'sync:nginx',
          'start:nginx',
        ]);
        expect(saw('log.error:Error starting service'), isTrue);
        expect(saw('report:Failed to start nginx'), isTrue);
        expect(events.any((e) => e.startsWith('save:')), isFalse);
        expect(events, isNot(contains('publish:force')));
      },
    );

    test(
      'a failed start after a running restart restores the prior flag',
      () async {
        final nginx = app(autoStart: true);
        observer.apps = [nginx];
        services.running.add('nginx');
        config.changed = true;
        services.restartError = Exception('restart failed');

        await workflow.startService(nginx, observer);

        expect(nginx.autoStartService, isTrue);
        expect(events.any((e) => e.startsWith('save:')), isFalse);
      },
    );

    test('a failed repository read escapes before any effect', () async {
      final nginx = app();
      observer.apps = [nginx];
      final failure = Exception('repository unavailable');
      store.readyError = failure;

      await expectLater(
        workflow.startService(nginx, observer),
        throwsA(same(failure)),
      );
      expect(events, ['store.ready']);
      expect(nginx.autoStartService, isFalse);
    });

    test('a disposed owner is never touched by a detached start', () async {
      final nginx = app();
      observer.isActive = false;

      await workflow.startService(nginx, observer);

      expect(events, ['store.ready']);
      expect(nginx.autoStartService, isFalse);
    });
  });

  group('stop', () {
    test('stops the service, clears the flag, saves and publishes', () async {
      final nginx = app(autoStart: true);

      await workflow.stopService(nginx, observer);

      expect(events, [
        'store.ready',
        'stop:nginx',
        'save:nginx',
        'publish:force',
      ]);
      expect(nginx.autoStartService, isFalse);
    });

    test('restores the previous flag when stopping fails', () async {
      final nginx = app(autoStart: true);
      services.stopError = Exception('stop failed');

      await workflow.stopService(nginx, observer);

      expect(nginx.autoStartService, isTrue);
      expect(events.take(2), ['store.ready', 'stop:nginx']);
      expect(saw('log.error:Error stopping service'), isTrue);
      expect(events.any((e) => e.startsWith('save:')), isFalse);
    });
  });

  group('quiet shutdown', () {
    test(
      'stops only running apps, sequentially, without flags or publish',
      () async {
        final first = app(appId: 'nginx', autoStart: true);
        final second = app(appId: 'apache', autoStart: true);
        final third = app(appId: 'redis', categories: const ['database']);
        observer.apps = [first, second, third];
        services.running.addAll(['nginx', 'apache']);

        await workflow.stopAllQuietly(observer);

        expect(events, [
          'isRunning:nginx',
          'stop:nginx',
          'isRunning:apache',
          'stop:apache',
          'isRunning:redis',
        ]);
        expect(first.autoStartService, isTrue);
        expect(second.autoStartService, isTrue);
        expect(events.any((e) => e.startsWith('save:')), isFalse);
        expect(events, isNot(contains('publish:force')));
      },
    );
  });

  group('tray stop all', () {
    test(
      'keeps per-app isolation, runs concurrently and publishes once',
      () async {
        final first = app(appId: 'nginx');
        final second = app(appId: 'apache');
        final idle = app(appId: 'postgres', categories: const ['database']);
        observer.apps = [first, second, idle];
        // Only the two services are running; the idle tool is filtered out.
        services.running.addAll(['nginx', 'apache']);
        services.failingApps.add('apache');
        first.serviceStatus = 'running';
        second.serviceStatus = 'running';

        await workflow.stopAllServices(observer);

        // The running filter reads all three, then the stop-all line is logged.
        expect(events.take(3), [
          'isRunning:nginx',
          'isRunning:apache',
          'isRunning:postgres',
        ]);
        expect(events[3], 'log.info:Tray: Stopping 2 services...');
        expect(events.where((e) => e == 'stop:nginx'), hasLength(1));
        expect(events.where((e) => e == 'stop:apache'), hasLength(1));
        expect(
          events.where((e) => e.startsWith('log.error:Error stopping apache')),
          hasLength(1),
        );
        expect(first.serviceStatus, 'stopped');
        expect(second.serviceStatus, isNot('stopped'));
        expect(events.where((e) => e == 'publish:force'), hasLength(1));
      },
    );
  });

  group('webserver passes', () {
    test(
      'reconfigure restarts running webservers and publishes once',
      () async {
        final running = app(appId: 'nginx');
        final stopped = app(appId: 'apache');
        final tool = app(appId: 'phpMyAdmin', categories: const ['tool']);
        observer.apps = [running, stopped, tool];
        services.running.add('nginx');

        await workflow.reconfigureWebservers(observer);

        expect(events.take(4), [
          'reconfigure',
          'isRunning:nginx',
          'restart:nginx',
          'isRunning:apache',
        ]);
        expect(events.where((e) => e == 'publish:force'), hasLength(1));
        expect(events, isNot(contains('restart:apache')));
        expect(events, isNot(contains('restart:phpMyAdmin')));
      },
    );

    test(
      'reconfigure without restart publishes once after the rewrite',
      () async {
        observer.apps = [app(appId: 'nginx')];

        await workflow.reconfigureWebservers(observer, restartRunning: false);

        expect(events, ['reconfigure', 'publish:force']);
        expect(events.any((e) => e.startsWith('isRunning')), isFalse);
      },
    );
  });

  group('restart', () {
    test('a UI restart logs and swallows the failure', () async {
      final nginx = app();
      services.restartError = Exception('restart failed');

      await workflow.restartService(nginx, observer);

      expect(events.first, 'restart:nginx');
      expect(saw('log.error:Error restarting service'), isTrue);
      expect(events, isNot(contains('publish:force')));
    });

    test('a Sites restart propagates the error', () async {
      final nginx = app();
      final failure = Exception('restart failed');
      services.restartError = failure;

      await expectLater(
        workflow.restartService(nginx, observer, rethrowOnError: true),
        throwsA(same(failure)),
      );
    });

    test('a successful restart publishes once', () async {
      final nginx = app();

      await workflow.restartService(nginx, observer);

      expect(events, ['restart:nginx', 'publish:force']);
    });
  });

  group('default PHP', () {
    test(
      'persists, updates flags, syncs, restarts running webservers, publishes',
      () async {
        final php83 = app(appId: 'php-8.3', categories: const ['language']);
        final php84 = app(appId: 'php-8.4', categories: const ['language']);
        php83.groupName = 'php';
        php84.groupName = 'php';
        php83.isDefault = true;
        final running = app(appId: 'nginx');
        final stopped = app(appId: 'apache');
        final uninstalledRunning = app(appId: 'caddy', installed: false);
        observer.apps = [php83, php84, running, stopped, uninstalledRunning];
        services.running.add('nginx');
        services.running.add('php-8.3');
        services.running.add('caddy');

        await workflow.changeDefaultPhp('php-8.4', observer);

        expect(events, [
          'store.ready',
          'setDefaultPhp:php-8.4',
          'sync:php-8.4',
          'isRunning:nginx',
          'log.info:Restarting nginx due to default PHP change...',
          'restart:nginx',
          'isRunning:apache',
          'publish:force',
        ]);
        // A running webserver that is not installed is never restarted.
        expect(events, isNot(contains('restart:caddy')));
        expect(php84.isDefault, isTrue);
        expect(php83.isDefault, isFalse);
      },
    );

    test(
      'a repository failure inside the boundary reports the banner',
      () async {
        final php = app(appId: 'php-8.4', categories: const ['language']);
        php.groupName = 'php';
        observer.apps = [php];
        store.readyError = Exception('repository unavailable');

        await workflow.changeDefaultPhp('php-8.4', observer);

        expect(events.first, 'store.ready');
        expect(saw('log.error:Error changing default PHP'), isTrue);
        expect(saw('report:Failed to change default PHP'), isTrue);
      },
    );
  });

  group('launcher', () {
    test(
      'RustFS defaults to :9001 and launches the loopback console',
      () async {
        final rustfs = app(appId: 'rustfs', categories: const ['storage']);

        await workflow.openApp(rustfs, observer);

        expect(events, [
          'rustfsAddress',
          'canLaunch:http://localhost:9001',
          'launch:http://localhost:9001',
        ]);
      },
    );

    test(
      'RustFS keeps only the port from the configured console address',
      () async {
        final rustfs = app(appId: 'rustfs', categories: const ['storage']);
        dashboardConfig.rustfsAddress = '127.0.0.1:9100';

        await workflow.openApp(rustfs, observer);

        expect(events, contains('launch:http://localhost:9100'));
      },
    );

    test('Meilisearch defaults to 127.0.0.1:7700', () async {
      final meili = app(appId: 'meilisearch', categories: const ['search']);

      await workflow.openApp(meili, observer);

      expect(events, [
        'meiliAddress',
        'canLaunch:http://127.0.0.1:7700',
        'launch:http://127.0.0.1:7700',
      ]);
    });

    test('Meilisearch normalizes a bare-port address to loopback', () async {
      final meili = app(appId: 'meilisearch', categories: const ['search']);
      dashboardConfig.meiliAddress = ':7701';

      await workflow.openApp(meili, observer);

      expect(events, contains('launch:http://localhost:7701'));
    });

    test(
      'a declined dashboard URL throws the exact message into the banner',
      () async {
        final rustfs = app(appId: 'rustfs', categories: const ['storage']);
        dashboardLauncher.canLaunchResult = false;

        await workflow.openApp(rustfs, observer);

        expect(events.take(2), [
          'rustfsAddress',
          'canLaunch:http://localhost:9001',
        ]);
        expect(saw('log.error:Error opening RustFS dashboard'), isTrue);
        expect(saw('report:Failed to open RustFS Dashboard'), isTrue);
        expect(events, isNot(contains('launch:http://localhost:9001')));
      },
    );

    test(
      'an ordinary app launches its executable after the existence check',
      () async {
        final compass = app(
          appId: 'mongodb-compass',
          categories: const ['tool'],
          execFilePath: '/fixture/Compass',
        );

        await workflow.openApp(compass, observer);

        expect(events, ['exists:/fixture/Compass', 'open:/fixture/Compass']);
      },
    );

    test('a missing executable reports the exact message', () async {
      final compass = app(
        appId: 'mongodb-compass',
        categories: const ['tool'],
        execFilePath: '/fixture/Compass',
      );
      files.existsResult = false;

      await workflow.openApp(compass, observer);

      expect(events.first, 'exists:/fixture/Compass');
      expect(saw('log.error:Error opening app'), isTrue);
      expect(saw('report:Failed to open mongodb-compass'), isTrue);
      expect(events.any((e) => e.startsWith('open:')), isFalse);
    });

    test('an app with no executable path returns without effects', () async {
      final compass = app(
        appId: 'mongodb-compass',
        categories: const ['tool'],
        execFilePath: null,
      );

      await workflow.openApp(compass, observer);

      expect(events, isEmpty);
    });

    test('an uninstalled app opens nothing', () async {
      final compass = app(appId: 'mongodb-compass', installed: false);

      await workflow.openApp(compass, observer);

      expect(events, isEmpty);
    });
  });

  group('PATH toggle', () {
    test('adds a missing shim, saves and publishes', () async {
      final tool = app(appId: 'composer');

      await workflow.togglePath(tool, observer);

      expect(events, [
        'store.ready',
        'addPath:composer',
        'save:composer',
        'publish:force',
      ]);
      expect(tool.isAddedToPath, isTrue);
    });

    test('removes an existing shim, saves and publishes', () async {
      final tool = app(appId: 'composer', addedToPath: true);

      await workflow.togglePath(tool, observer);

      expect(events, [
        'store.ready',
        'removePath:composer',
        'save:composer',
        'publish:force',
      ]);
      expect(tool.isAddedToPath, isFalse);
    });

    test('an app without a CLI path or install is a no-op', () async {
      final uninstalled = app(appId: 'composer', installed: false);
      final noCli = app(appId: 'composer2', cliFilePath: null);

      await workflow.togglePath(uninstalled, observer);
      await workflow.togglePath(noCli, observer);

      expect(events, isEmpty);
    });

    test('a failed PATH change logs without saving or publishing', () async {
      final tool = app(appId: 'composer');
      path.addError = Exception('symlink denied');

      await workflow.togglePath(tool, observer);

      expect(tool.isAddedToPath, isFalse);
      expect(events.take(2), ['store.ready', 'addPath:composer']);
      expect(saw('log.error:Error toggling PATH'), isTrue);
    });
  });
}

class _Services implements AppRuntimeServices {
  _Services(this.events);

  final List<String> events;
  final Set<String> running = {};
  final Set<String> failingApps = {};
  Object? startError;
  Object? stopError;
  Object? restartError;

  @override
  bool isRunning(String appId) {
    events.add('isRunning:$appId');
    return running.contains(appId);
  }

  @override
  Future<void> start(AppModel app, {void Function()? onStatusChange}) async {
    events.add('start:${app.appId}');
    if (startError != null) throw startError!;
    running.add(app.appId);
  }

  @override
  Future<void> stop(AppModel app) async {
    events.add('stop:${app.appId}');
    if (stopError != null || failingApps.contains(app.appId)) {
      throw stopError ?? Exception('stop failed');
    }
    running.remove(app.appId);
  }

  @override
  Future<void> restart(AppModel app, {void Function()? onStatusChange}) async {
    events.add('restart:${app.appId}');
    if (restartError != null) throw restartError!;
    running.add(app.appId);
  }
}

class _Config implements AppRuntimeConfig {
  _Config(this.events);

  final List<String> events;
  bool changed = false;

  @override
  Future<bool> syncInterAppConfigs(
    AppModel currentApp,
    List<AppModel> allApps,
  ) async {
    events.add('sync:${currentApp.appId}');
    return changed;
  }

  @override
  Future<void> reconfigureWebservers(
    List<AppModel> apps,
    void Function(String message) logInfo,
  ) async {
    events.add('reconfigure');
  }
}

class _Store implements AppRuntimeStore {
  _Store(this.events);

  final List<String> events;
  Object? readyError;

  @override
  Future<void> ready() async {
    events.add('store.ready');
    if (readyError != null) throw readyError!;
  }

  @override
  Future<void> save(AppModel app) async => events.add('save:${app.appId}');

  @override
  Future<void> setDefaultPhp(String appId) async =>
      events.add('setDefaultPhp:$appId');

  @override
  Future<void> delete(String appId) async => events.add('delete:$appId');
}

class _Path implements AppRuntimePath {
  _Path(this.events);

  final List<String> events;
  Object? addError;

  @override
  Future<void> addAppToPath(AppPathRegistration request) async {
    events.add('addPath:${request.appId}');
    if (addError != null) throw addError!;
  }

  @override
  Future<void> removeAppFromPath(AppPathRegistration request) async =>
      events.add('removePath:${request.appId}');
}

class _Files implements AppRuntimeFiles {
  _Files(this.events);

  final List<String> events;
  bool existsResult = true;

  @override
  Future<bool> exists(String path) async {
    events.add('exists:$path');
    return existsResult;
  }
}

class _Executables implements AppExecutableLauncher {
  _Executables(this.events);

  final List<String> events;

  @override
  Future<void> open(String path) async => events.add('open:$path');
}

class _DashboardConfig implements AppDashboardConfig {
  _DashboardConfig(this.events);

  final List<String> events;
  String? rustfsAddress;
  String? meiliAddress;

  @override
  Future<String?> rustfsConsoleAddress() async {
    events.add('rustfsAddress');
    return rustfsAddress;
  }

  @override
  Future<String?> meilisearchHttpAddr(AppModel app) async {
    events.add('meiliAddress');
    return meiliAddress;
  }
}

class _DashboardLauncher implements AppDashboardLauncher {
  _DashboardLauncher(this.events);

  final List<String> events;
  bool canLaunchResult = true;

  @override
  Future<bool> canLaunch(String url) async {
    events.add('canLaunch:$url');
    return canLaunchResult;
  }

  @override
  Future<void> launch(String url) async => events.add('launch:$url');
}

class _Log implements AppRuntimeLogSink {
  _Log(this.events);

  final List<String> events;

  @override
  void info(String message) => events.add('log.info:$message');

  @override
  void error(String message) => events.add('log.error:$message');
}

class _Observer implements AppRuntimeObserver {
  _Observer(this.events, this.apps);

  final List<String> events;
  List<AppModel> apps;
  @override
  bool isActive = true;

  @override
  List<AppModel> currentApps() => apps;

  @override
  void publish({bool force = false}) =>
      events.add(force ? 'publish:force' : 'publish');

  @override
  void reportError(String message) => events.add('report:$message');
}
