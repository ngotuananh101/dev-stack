import '../domain/app_installation.dart';
import '../domain/app_model.dart';
import '../domain/app_runtime.dart';

/// Orders the service, launcher, PATH and default-PHP runtime actions for the
/// Apps feature.
///
/// Every effect is reached through a typed port the app composition binds, so
/// this workflow never reads a provider or a notifier. It preserves the legacy
/// statement order, catch boundaries, flag restores, log lines and user-facing
/// error copy: the page, startup pass, tray, Sites and Settings callers keep
/// their exact behavior while the owner delegates here.
class AppRuntimeWorkflow {
  const AppRuntimeWorkflow({
    required this.services,
    required this.config,
    required this.store,
    required this.path,
    required this.files,
    required this.executables,
    required this.dashboardConfig,
    required this.dashboardLauncher,
    required this.log,
  });

  final AppRuntimeServices services;
  final AppRuntimeConfig config;
  final AppRuntimeStore store;
  final AppRuntimePath path;
  final AppRuntimeFiles files;
  final AppExecutableLauncher executables;
  final AppDashboardConfig dashboardConfig;
  final AppDashboardLauncher dashboardLauncher;
  final AppRuntimeLogSink log;

  /// Starts [app], syncing webserver config first.
  ///
  /// The repository is awaited before the try block, exactly as the
  /// predecessor resolved it outside the catch boundary. The auto-start flag is
  /// persisted only after the operation succeeds and restored on failure.
  ///
  /// A detached startup pass may outlive the owner that launched it; when
  /// [AppRuntimeObserver.isActive] turns false the workflow stops before
  /// touching a process or publishing through a disposed owner.
  Future<void> startService(AppModel app, AppRuntimeObserver observer) async {
    // Persist the autoStart flag only AFTER the service actually starts.
    // Saving it first means a failed start still records "auto-start on boot"
    // for a service that can't run — a lie that survives restarts.
    await store.ready();
    if (!observer.isActive) return;
    final previousAutoStart = app.autoStartService;
    try {
      // A stopped webserver reads integrations at startup. Write them before
      // spawning it; if it is already running, only reload changed configs.
      final wasRunning = services.isRunning(app.appId);
      var configsChanged = false;
      if (app.categories.contains('webserver')) {
        configsChanged = await config.syncInterAppConfigs(
          app,
          observer.currentApps(),
        );
      }

      if (!observer.isActive) return;
      if (wasRunning && configsChanged) {
        await services.restart(
          app,
          onStatusChange: () => observer.publish(force: true),
        );
      } else {
        await services.start(
          app,
          onStatusChange: () => observer.publish(force: true),
        );
      }

      app.autoStartService = true;
      await store.save(app);

      observer.publish(force: true);
    } catch (e) {
      // Restore the flag so a failed start doesn't poison persisted state.
      app.autoStartService = previousAutoStart;
      log.error('Error starting service: $e');
      if (app.categories.contains('webserver')) {
        // A disposed owner cannot publish an error banner; report only while
        // the observer still has a live owner behind it.
        if (observer.isActive) {
          observer.reportError('Failed to start ${app.name}: $e');
        }
      }
    }
  }

  /// Stops [app] and persists the cleared auto-start flag.
  ///
  /// The repository is awaited before the try block; a failed stop restores the
  /// previous flag.
  Future<void> stopService(AppModel app, AppRuntimeObserver observer) async {
    await store.ready();
    final previousAutoStart = app.autoStartService;
    try {
      await services.stop(app);

      app.autoStartService = false;
      await store.save(app);

      observer.publish(force: true);
    } catch (e) {
      app.autoStartService = previousAutoStart;
      log.error('Error stopping service: $e');
    }
  }

  /// Adds or removes the app's CLI shims and persists the flag.
  ///
  /// The guard and repository await precede the try block. PATH is applied
  /// before the metadata save and publication, matching the predecessor.
  Future<void> togglePath(AppModel app, AppRuntimeObserver observer) async {
    if (!app.isInstalled || app.cliFilePath == null) return;

    await store.ready();

    try {
      if (!app.isAddedToPath) {
        await path.addAppToPath(AppPathRegistration.fromApp(app));
        app.isAddedToPath = true;
      } else {
        await path.removeAppFromPath(AppPathRegistration.fromApp(app));
        app.isAddedToPath = false;
      }

      await store.save(app);
      observer.publish(force: true);
    } catch (e) {
      log.error('Error toggling PATH: $e');
    }
  }

  /// Stops every published running app sequentially, without touching flags
  /// and without publishing. Failures propagate to the shutdown caller.
  Future<void> stopAllQuietly(AppRuntimeObserver observer) async {
    for (final app in observer.currentApps()) {
      if (services.isRunning(app.appId)) {
        await services.stop(app);
      }
    }
    // Không gọi publish vì app sắp tắt
  }

  /// Rewrites webserver config, then either restarts running webservers or
  /// publishes once, matching the `restartRunning` split.
  Future<void> reconfigureWebservers(
    AppRuntimeObserver observer, {
    bool restartRunning = true,
  }) async {
    await config.reconfigureWebservers(
      observer.currentApps(),
      (message) => log.info('Network Sync: $message'),
    );

    if (restartRunning) {
      await restartRunningWebservers(observer);
    } else {
      observer.publish(force: true);
    }
  }

  /// Restarts each installed, running webserver once, then publishes once.
  Future<void> restartRunningWebservers(AppRuntimeObserver observer) async {
    for (final app in observer.currentApps().where(
      (app) =>
          app.isInstalled &&
          app.categories.contains('webserver') &&
          services.isRunning(app.appId),
    )) {
      await services.restart(
        app,
        onStatusChange: () => observer.publish(force: true),
      );
    }

    observer.publish(force: true);
  }

  /// Restarts a single app.
  ///
  /// UI buttons use the default fire-and-forget behavior (log only); the Sites
  /// coalescer passes [rethrowOnError] so a silent success cannot mask a failed
  /// reload.
  Future<void> restartService(
    AppModel app,
    AppRuntimeObserver observer, {
    bool rethrowOnError = false,
  }) async {
    try {
      await services.restart(
        app,
        onStatusChange: () => observer.publish(force: true),
      );
      observer.publish(force: true);
    } catch (e) {
      log.error('Error restarting service: $e');
      // By default this is fire-and-forget from UI buttons, so we don't
      // surface the failure. Callers that must know whether the restart
      // actually succeeded (e.g. the webserver restart coalescer in
      // Sites) pass [rethrowOnError: true] so a silent "success"
      // can't mask a failed reload of config changes.
      if (rethrowOnError) rethrow;
    }
  }

  /// Persists the default PHP, updates the in-memory flags, syncs configs and
  /// restarts only installed running webservers, then publishes.
  ///
  /// The repository is resolved inside the catch boundary here, preserving the
  /// predecessor's difference from start/stop.
  Future<void> changeDefaultPhp(
    String appId,
    AppRuntimeObserver observer,
  ) async {
    try {
      // The repository is resolved inside the catch boundary, matching the
      // predecessor's default-PHP body.
      await store.ready();
      final allApps = observer.currentApps();

      // 1. Update DB
      await store.setDefaultPhp(appId);

      // 2. Update local state
      for (final a in allApps) {
        if (a.groupName == 'php') {
          a.isDefault = (a.appId == appId);
        }
      }

      // 3. Sync configs (PMA needs to point to new PHP port)
      final targetApp = allApps.firstWhere((a) => a.appId == appId);
      await config.syncInterAppConfigs(targetApp, allApps);

      // 4. Restart Web Servers if running
      final webServers = allApps.where(
        (a) => a.isInstalled && a.categories.contains('webserver'),
      );
      for (final ws in webServers) {
        if (services.isRunning(ws.appId)) {
          log.info('Restarting ${ws.name} due to default PHP change...');
          await services.restart(
            ws,
            onStatusChange: () => observer.publish(force: true),
          );
        }
      }

      observer.publish(force: true);
    } catch (e) {
      log.error('Error changing default PHP: $e');
      observer.reportError('Failed to change default PHP: $e');
    }
  }

  /// Opens the app's dashboard or executable.
  ///
  /// The installed guard runs before any effect. RustFS and Meilisearch read
  /// their typed settings, apply the legacy defaults and loopback
  /// normalization, check `canLaunch` before launching and throw the exact
  /// message when it declines. The ordinary branch returns early without an
  /// executable and checks file existence before launching.
  Future<void> openApp(AppModel app, AppRuntimeObserver observer) async {
    if (!app.isInstalled) return;

    // Special handling for RustFS Dashboard
    if (app.appId == 'rustfs') {
      try {
        final consoleAddress = await dashboardConfig.rustfsConsoleAddress();
        final address = consoleAddress ?? ':9001';
        final port = address.split(':').last;
        final url = 'http://localhost:$port';

        if (await dashboardLauncher.canLaunch(url)) {
          await dashboardLauncher.launch(url);
        } else {
          throw Exception('Could not launch $url');
        }
        return;
      } catch (e) {
        log.error('Error opening RustFS dashboard: $e');
        observer.reportError('Failed to open RustFS Dashboard: $e');
        return;
      }
    }

    // Special handling for Meilisearch Dashboard
    if (app.appId == 'meilisearch') {
      try {
        final httpAddr = await dashboardConfig.meilisearchHttpAddr(app);
        final address = httpAddr ?? '127.0.0.1:7700';

        // Handle both "127.0.0.1:7700" and ":7700" formats
        String url;
        if (address.startsWith(':')) {
          url = 'http://localhost$address';
        } else {
          url = 'http://$address';
        }

        if (await dashboardLauncher.canLaunch(url)) {
          await dashboardLauncher.launch(url);
        } else {
          throw Exception('Could not launch $url');
        }
        return;
      } catch (e) {
        log.error('Error opening Meilisearch dashboard: $e');
        observer.reportError('Failed to open Meilisearch Dashboard: $e');
        return;
      }
    }

    if (app.execFilePath == null) return;

    try {
      if (await files.exists(app.execFilePath!)) {
        await executables.open(app.execFilePath!);
      } else {
        throw Exception('Executable not found at ${app.execFilePath}');
      }
    } catch (e) {
      log.error('Error opening app: $e');
      observer.reportError('Failed to open ${app.name}: $e');
    }
  }

  /// Tray Stop All: stops installed running services concurrently, isolates
  /// per-app failures and publishes once after all settle.
  Future<void> stopAllServices(AppRuntimeObserver observer) async {
    final apps = observer.currentApps();

    // Lọc ra các app đang chạy
    final runningApps = apps
        .where(
          (app) =>
              app.isInstalled && app.isService && services.isRunning(app.appId),
        )
        .toList();

    log.info('Tray: Stopping ${runningApps.length} services...');

    // Dừng tất cả song song để tăng tốc độ
    await Future.wait(
      runningApps.map((app) async {
        try {
          await services.stop(app);
          app.serviceStatus = 'stopped';
        } catch (e) {
          log.error('Error stopping ${app.name}: $e');
        }
      }),
    );

    observer.publish(force: true);
  }
}
