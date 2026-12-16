import '../../../shared/utils/batch_models.dart';
import '../domain/app_installation.dart';
import '../domain/app_model.dart';

/// Orders the install, update, cancel and uninstall effects for the Apps
/// feature.
///
/// This is the single extracted workflow the preflight asks for: it decides
/// when to check prerequisites, stop a service, carry data over, install,
/// persist metadata, swap PATH entries, clean old binaries and roll back. It
/// never downloads, extracts, validates checksums, resolves binaries or edits
/// SDK environment itself — those stay in the data adapter behind
/// [AppInstallationInstaller]. It also never reads a provider or a notifier:
/// the owner passes in its publication and cancellation-registry capabilities.
///
/// The side-effect order and the exact user-facing strings mirror the legacy
/// `Apps.toggleInstallation`/`uninstall` bodies so this extraction changes no
/// behavior beyond the newly explicit version intent.
class AppInstallationWorkflow {
  const AppInstallationWorkflow({
    required this.store,
    required this.installer,
    required this.services,
    required this.path,
    required this.files,
    required this.environment,
    required this.log,
    required this.clock,
    required this.changeDefaultPhp,
    required this.togglePath,
  });

  final AppInstallationStore store;
  final AppInstallationInstaller installer;
  final AppInstallationServices services;
  final AppInstallationPath path;
  final AppInstallationFiles files;
  final AppInstallationEnvironment environment;
  final AppInstallationLogSink log;
  final AppInstallationClock clock;
  final AppInstallationDefaultPhp changeDefaultPhp;
  final AppInstallationPathToggle togglePath;

  /// Installs, updates or (when no version is selected) uninstalls [app].
  ///
  /// [version] is the explicit picked version for a first install or an
  /// update; null means the intent carries no version, which is the legacy
  /// uninstall path for an already installed app.
  Future<void> run(
    AppModel app, {
    required String? version,
    required AppInstallationObserver observer,
    required AppInstallationRegistry registry,
  }) async {
    // The predecessor awaited the repository here, outside its guard and both
    // try blocks. A pending or failed store throws to the caller before any
    // effect, publication or error banner.
    await store.ready();

    // Guard against concurrent installation
    if (app.status == 'installing') return;

    if (!app.isInstalled) {
      await _firstInstall(app, version, observer, registry);
    } else if (version != null && version != app.installedVersion) {
      await _update(app, version, observer, registry);
    } else {
      await _uninstall(app, observer);
    }

    observer.publish(force: true);
  }

  /// Uninstalls [app] only.
  ///
  /// A direct uninstall never falls through a generic toggle, so a stale
  /// version intent cannot turn it into an update. Readiness precedes every
  /// effect exactly as in [run].
  Future<void> uninstall(
    AppModel app, {
    required AppInstallationObserver observer,
  }) async {
    await store.ready();
    await _uninstall(app, observer);
  }

  Future<void> _firstInstall(
    AppModel app,
    String? version,
    AppInstallationObserver observer,
    AppInstallationRegistry registry,
  ) async {
    final installVersion = version ?? 'latest';

    try {
      // Rules for phpMyAdmin
      if (app.appId == 'phpMyAdmin') {
        final allApps = observer.currentApps();
        final hasWebServer = allApps.any(
          (a) => a.isInstalled && a.categories.contains('webserver'),
        );
        final hasPhp = allApps.any(
          (a) => a.isInstalled && a.groupName == 'php',
        );

        if (!hasWebServer || !hasPhp) {
          final error = !hasWebServer
              ? 'Please install Nginx, Apache, or Caddy first.'
              : 'Please install at least one PHP version first.';
          app.addLog('Error: $error');
          throw Exception(error);
        }
      }

      // Update status to installing
      app.status = 'installing';
      app.installProgress = 0.0;
      app.installStatus = 'Starting...';
      app.installLogs = []; // Clear old logs
      observer.publish(force: true); // Notify UI of in-memory change

      final cancelToken = CancelToken();
      registry.register(app.appId, cancelToken);

      final installPath = await installer.install(
        app,
        installVersion,
        cancelToken: cancelToken,
        onProgress: (progress, status, {downloadedBytes, totalBytes}) {
          final statusChanged = app.installStatus != status;
          app.installProgress = progress;
          app.installStatus = status;
          app.downloadedBytes = downloadedBytes;
          app.totalBytes = totalBytes;
          // Force UI refresh on phase changes so status text is never stuck
          // on "Downloading..." while extraction/config is already running.
          observer.publish(force: statusChanged);
        },
        onLog: (message) {
          app.addLog(message);
          observer.publish();
        },
      );
      registry.unregister(app.appId);

      app.isInstalled = true;
      app.status = 'installed';
      app.location = installPath;
      app.installedVersion = installVersion;
      app.installedAt = clock.now();
      app.installProgress = null;
      app.installStatus = null;

      await store.save(app);

      // Auto set default PHP if it's the first one
      if (app.groupName == 'php') {
        final allApps = observer.currentApps();
        final otherPhp = allApps.where(
          (a) => a.isInstalled && a.groupName == 'php' && a.appId != app.appId,
        );
        if (otherPhp.isEmpty) {
          await store.setDefaultPhp(app.appId);
          app.isDefault = true;
        }
      }

      // Post-install orchestration
      final allApps = observer.currentApps();
      await installer.syncInterAppConfigs(
        app,
        allApps,
        onLog: (m) => app.addLog(m),
      );

      // Auto add to PATH if requested
      if (app.addPathAfterInstall && app.cliFilePath != null) {
        await togglePath(app);
      }

      observer.publish(force: true);
    } on InstallationCancelledException {
      // The user cancelled: return to "not installed" without an error banner.
      registry.unregister(app.appId);
      app.status = 'not_installed';
      app.installProgress = null;
      app.installStatus = null;
      app.downloadedBytes = null;
      app.totalBytes = null;
      app.addLog('Installation cancelled.');
      observer.publish(force: true);
    } catch (e) {
      registry.unregister(app.appId);
      log.error('Installation failed: $e');
      app.status = 'not_installed';
      app.installProgress = null;
      app.installStatus = null;

      // Notify UI of error
      observer.reportError(e.toString());

      observer.publish(force: true);
    }
  }

  Future<void> _update(
    AppModel app,
    String newVersion,
    AppInstallationObserver observer,
    AppInstallationRegistry registry,
  ) async {
    final oldPath = app.location;
    final oldVersion = app.installedVersion;
    var dataCarried = false;
    var wasInPath = app.isAddedToPath;
    // `installer.install` rewrites the detected binary paths in place
    // before the update can still fail (download/extract/config/restart).
    // Keep the old ones so a failed or cancelled update does not leave the
    // app pointing at the new version's binaries while `installedVersion`
    // and `location` are rolled back to the old install.
    final oldExecFilePath = app.execFilePath;
    final oldCliFilePath = app.cliFilePath;

    try {
      app.status = 'installing';
      app.installProgress = 0.0;
      app.installStatus = 'Updating to $newVersion...';
      app.installLogs = [];
      observer.publish(force: true);

      // 0. Stop service if running before update
      if (services.isRunning(app.appId)) {
        log.info('Stopping service before update: ${app.name}');
        await services.stop(app);
      }

      // Force-kill only this app's recorded PID (if any). Do NOT use
      // forceKillByNames([execFile, cliFile]) here — an image-name match
      // such as "php.exe" would also kill any unrelated PHP process on
      // the machine.
      final existingPid = app.servicePid ?? 0;
      if (existingPid > 0) {
        await services.forceKillPid(app.appId, existingPid);
        app.servicePid = null;
      }

      // Safety delay for Windows file handles
      await clock.delay(const Duration(seconds: 1));

      // 1. Carry the existing data directory over to the new version key
      // BEFORE installing, so initialization sees a populated data dir and
      // skips re-initializing (which would otherwise start from empty).
      dataCarried = await installer.carryOverDataDir(
        app.appId,
        oldVersion,
        newVersion,
        (m) {
          app.addLog(m);
          observer.publish();
        },
      );

      // 2. Download and install new version to a new folder
      final cancelToken = CancelToken();
      registry.register(app.appId, cancelToken);

      final newInstallPath = await installer.install(
        app,
        newVersion,
        cancelToken: cancelToken,
        onProgress: (progress, status, {downloadedBytes, totalBytes}) {
          app.installProgress = progress;
          app.installStatus = status;
          app.downloadedBytes = downloadedBytes;
          app.totalBytes = totalBytes;
          observer.publish();
        },
        onLog: (message) {
          app.addLog(message);
          observer.publish();
        },
      );
      registry.unregister(app.appId);

      // 3. Manage PATH if needed
      if (wasInPath) {
        // Remove old shim
        await path.removeAppFromPath(AppPathRegistration.fromApp(app));
        // Add new shim (app object now has new cliFilePath from installer.install)
        await path.addAppToPath(AppPathRegistration.fromApp(app));
        app.isAddedToPath = true;
      }

      // 4. Update state and persist BEFORE deleting anything. If the write
      // fails, the old install is still on disk and the rollback below can
      // point the app back at it.
      app.isInstalled = true;
      app.status = 'installed';
      app.location = newInstallPath;
      app.installedVersion = newVersion;
      app.installedAt = clock.now();
      app.installProgress = null;
      app.installStatus = null;
      app.selectedVersion = null; // Clear selected version after update

      await store.save(app);

      // 5. Delete old version folder. Never delete data directories here:
      // this is a version swap, not an uninstall. The new version is now
      // the persisted one, so the old binaries are safe to remove.
      if (oldPath != null) {
        await installer.delete(
          oldPath,
          app.appId,
          oldVersion,
          deleteData: false,
        );
      }

      // The upgrade is committed: the app now points at `newVersion`, so the
      // carried data is where it belongs and must not be rolled back. Keep
      // the outcome itself: only a data dir that was actually carried over
      // may be cleaned up below. A `false` here can mean the old cluster
      // was deliberately preserved (PostgreSQL major change) or that a
      // non-empty destination already existed — deleting it would destroy
      // the user's only copy.
      final dataWasCarried = dataCarried;
      dataCarried = false;

      // Post-install orchestration
      final allApps = observer.currentApps();
      await installer.syncInterAppConfigs(
        app,
        allApps,
        onLog: (m) => app.addLog(m),
      );

      // The upgrade is fully committed (persisted + inter-app config
      // synced). If carry-over fell back to copy, the old version-keyed
      // data dir is now a stale, orphaned copy — remove it so disk usage
      // matches the running version. A rename-style carry-over already
      // vacated this path, so this is a no-op for it.
      //
      // Only when data was actually carried: `carryOverDataDir` returns
      // false when it deliberately left the old dir in place (PostgreSQL
      // major-version change, non-empty destination), and that directory is
      // the user's only data.
      if (dataWasCarried && oldVersion != null) {
        final oldDataDir = files.versionedDataDirPath(app.appId, oldVersion);
        if (oldDataDir != null && files.directoryExists(oldDataDir)) {
          try {
            await files.deleteDirectory(oldDataDir);
            app.addLog(
              'Removed orphaned data directory for $oldVersion: $oldDataDir',
            );
          } catch (cleanupError) {
            app.addLog(
              'Could not remove orphaned data directory '
              '$oldDataDir: $cleanupError',
            );
          }
        }
      }

      observer.publish(force: true);
    } on InstallationCancelledException {
      // Cancelled update: roll the data back and restore the old version,
      // but stay silent — this is a deliberate stop, not a failure.
      registry.unregister(app.appId);
      if (dataCarried) {
        try {
          await installer.rollbackCarriedDataDir(
            app.appId,
            oldVersion,
            newVersion,
            (m) {
              app.addLog(m);
              observer.publish();
            },
          );
        } catch (rollbackError) {
          log.error(
            'Data rollback failed after a cancelled update: $rollbackError',
          );
        }
      }

      app.status = 'installed'; // Revert to the old version
      app.installProgress = null;
      app.installStatus = null;
      app.downloadedBytes = null;
      app.totalBytes = null;
      app.isAddedToPath = wasInPath;
      if (oldPath != null) {
        app.location = oldPath;
      }
      app.installedVersion = oldVersion;
      // installer.install() may already have repointed these at the new
      // version's files before the cancel; the old install is still what
      // `installedVersion` and `location` describe now.
      app.execFilePath = oldExecFilePath;
      app.cliFilePath = oldCliFilePath;
      app.selectedVersion = null;
      // Clear the logs: the modal treats "installed + non-empty logs" as the
      // just-finished completion screen, and a cancelled update should fall
      // back to the version picker instead of claiming success.
      app.installLogs = [];

      observer.publish(force: true);
    } catch (e) {
      registry.unregister(app.appId);
      log.error('Update failed: $e');

      var userMessage = e.toString();

      // The app is still recorded at `oldVersion`, so its data must be too.
      if (dataCarried) {
        try {
          await installer.rollbackCarriedDataDir(
            app.appId,
            oldVersion,
            newVersion,
            (m) {
              app.addLog(m);
              observer.publish();
            },
          );
        } catch (rollbackError) {
          log.error('Data rollback failed after a failed update: $rollbackError');
          userMessage =
              '$userMessage\n\nData rollback also failed: $rollbackError';
        }
      }

      app.status = 'installed'; // Revert to installed
      app.installProgress = null;
      app.installStatus = null;
      app.isAddedToPath = wasInPath;
      if (oldPath != null) {
        app.location = oldPath;
      }
      app.installedVersion = oldVersion;
      // Same reason as the cancelled branch: the binary paths belong to
      // the install that `location`/`installedVersion` still describe.
      app.execFilePath = oldExecFilePath;
      app.cliFilePath = oldCliFilePath;
      app.selectedVersion = null;

      observer.reportError(userMessage);

      observer.publish(force: true);
    }
  }

  Future<void> _uninstall(
    AppModel app,
    AppInstallationObserver observer,
  ) async {
    final allApps = observer.currentApps();
    try {
      final wasDefault = app.isDefault;

      // Stop service if running
      if (services.isRunning(app.appId)) {
        log.info('Stopping service before uninstallation: ${app.name}');
        await services.stop(app);
      }

      // Only target the recorded runtime on Linux: portable and system PHP
      // share executable names with other installations. Retain the legacy
      // Windows image-name cleanup, where open files prevent directory deletion.
      final uninstallPid = app.servicePid ?? 0;
      if (uninstallPid > 0) {
        await services.forceKillPid(app.appId, uninstallPid);
        app.servicePid = null;
      }
      if (environment.isWindows) {
        await services.forceKillByNames([app.execFile ?? '', app.cliFile ?? '']);
      }

      // Safety delay for Windows file handles
      await clock.delay(const Duration(seconds: 1));

      if (app.location != null) {
        if (app.appId == 'pyenv') {
          await installer.cleanupPyenv(
            app.location!,
            (m) => app.addLog(m),
          );
        }

        // Remove the files first. A delete can fail on Windows while a binary
        // is still in use; unwiring `JAVA_HOME` / `GOROOT` before that would
        // leave the app listed and installed but unable to start, which is
        // worse than the stale variables this cleanup exists to remove.
        await installer.delete(
          app.location!,
          app.appId,
          app.installedVersion,
        );

        // Only now undo the SDK wiring, with the path still in hand:
        // `app.location` is cleared a few lines below.
        await installer.cleanupSdkRuntime(
          appId: app.appId,
          installPath: app.location!,
          logInfo: (m) => app.addLog(m),
        );
      }

      app.isInstalled = false;
      app.isDefault = false;
      app.status = 'not_installed';
      app.installedVersion = null;
      app.location = null;
      app.installedAt = null;
      app.execFilePath = null;
      app.cliFilePath = null;

      await store.delete(app.appId);

      // 2. Handle Default PHP reassignment
      if (wasDefault && app.groupName == 'php') {
        final remainingPhps = allApps
            .where(
              (a) =>
                  a.isInstalled && a.groupName == 'php' && a.appId != app.appId,
            )
            .toList();
        if (remainingPhps.isNotEmpty) {
          // Find most recently installed
          remainingPhps.sort(
            (a, b) => (b.installedAt ?? DateTime(0)).compareTo(
              a.installedAt ?? DateTime(0),
            ),
          );
          await changeDefaultPhp(remainingPhps.first.appId);
        }
      }

      // Remove from PATH if added
      if (app.isAddedToPath) {
        await path.removeAppFromPath(AppPathRegistration.fromApp(app));
        app.isAddedToPath = false;
      }

      // Remove Composer if this was the last PHP version
      if (app.groupName == 'php') {
        final remainingPhps = allApps.where(
          (a) => a.isInstalled && a.groupName == 'php' && a.appId != app.appId,
        );
        if (remainingPhps.isEmpty) {
          log.info('Last PHP uninstalled, removing Composer...');
          await installer.uninstallComposer();
        }
      }

      observer.publish(force: true);
    } catch (e) {
      log.error('Uninstallation failed: $e');
      observer.reportError(e.toString());
    }
  }
}
