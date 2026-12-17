import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:nativeapi/nativeapi.dart' show Application;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:toastification/toastification.dart';
import 'package:window_manager/window_manager.dart';

import 'core/config/app_brand.dart';
import 'core/config/app_config.dart';
import 'core/database/app_database.dart';
import 'core/database/app_database_provider.dart';
import 'core/database/database_bootstrap.dart';
import 'core/database/sqlite_smoke_check.dart';
import 'core/database/windows_profile_migration.dart';
import 'core/services/window_api.dart';
import 'core/theme/app_theme.dart';
import 'core/theme/app_radius.dart';

import 'shared/providers/navigation_provider.dart';
import 'shared/providers/sidebar_provider.dart';
import 'shared/layouts/sidebar.dart';
import 'shared/layouts/app_header.dart';
import 'app/application/desktop_lifecycle.dart';
import 'app/application/windows_profile_startup.dart';
import 'app/providers/apps_bindings.dart';
import 'app/providers/cron_bindings.dart';
import 'app/providers/databases_bindings.dart';
import 'app/providers/desktop_bindings.dart';
import 'app/providers/hosts_bindings.dart';
import 'app/providers/logs_bindings.dart';
import 'app/providers/sites_bindings.dart';
import 'app/providers/supervisor_bindings.dart';
import 'app/providers/system_bindings.dart';
import 'app/providers/tunnels_bindings.dart';
import 'features/apps/presentation/apps_page.dart';
import 'features/apps/data/apps_provider.dart';
import 'features/logs/presentation/logs_page.dart';
import 'features/databases/presentation/databases_page.dart';
import 'features/hosts/presentation/hosts_page.dart';
import 'features/settings/presentation/settings_page.dart';
import 'features/sites/presentation/sites_page.dart';
import 'features/tunnels/presentation/tunnels_page.dart';
import 'features/supervisor/presentation/supervisor_page.dart';
import 'features/cron/presentation/cron_page.dart';
import 'features/cron/presentation/providers/cron_dependencies.dart';
import 'features/supervisor/presentation/providers/supervisor_dependencies.dart';
import 'shared/utils/app_dialogs.dart';
import 'app/providers/ssl_bindings.dart';
import 'core/services/ssl_preference.dart' show InstallStatus;
import 'core/services/linux_desktop_service.dart';

void main(List<String> arguments) async {
  // This explicit verification mode bypasses plugins, desktop integration,
  // settings bootstrap, and every managed service. Never use a real profile.
  if (arguments.isNotEmpty && arguments.first == '--sqlite-smoke-test') {
    if (arguments.length != 2) exit(64);
    try {
      runSqliteSmokeCheck(Directory(arguments[1]));
      exit(0);
    } catch (_) {
      stderr.writeln('SQLite packaged smoke verification failed');
      exit(1);
    }
  }
  WidgetsFlutterBinding.ensureInitialized();

  if (Platform.isLinux) {
    // Writes ~/.local/share/applications/<appId>.desktop and installs the
    // hicolor icon. On a first run that is a bundle read plus up to three
    // subprocesses (chmod, update-desktop-database, gtk-update-icon-cache),
    // and awaiting it here held the first frame back for all of it. Nothing
    // before the first build depends on the installed files: both the window
    // and the tray icon fall back to the bundled asset until
    // `_cachedIconPath` is filled in, so the work just runs alongside startup.
    unawaited(LinuxDesktopService.ensureDesktopIntegration());
  }

  final packageInfo = await PackageInfo.fromPlatform();
  final appVersion = packageInfo.version;
  final title = '$appDisplayName v$appVersion';

  if (Platform.isWindows) {
    // A launch to the tray never activates the HWND, so get it from the runner.
    await adoptWindowsRunnerWindow();
  }

  // The runners own the window's geometry, style, and visibility: both
  // create it at its final size, centered and frameless, and show it only
  // once the first frame is rendered (Linux: `linux/runner/my_application.cc`,
  // Windows: `windows/runner/main.cpp` + `win32_window.cpp`). Dart used to
  // resize, center, and show the window here, before the first frame, and
  // that dropped the first frame often enough to open a blank window until
  // the next resize — so this callback sets only what is neither geometry
  // nor visibility: the versioned title, the transparent background, and
  // the taskbar icon. `whenCurrentWindow` waits for the window on the
  // platforms where it is not discoverable before it is shown; with no
  // window at all — a unit test — nothing here runs.
  whenCurrentWindow((window) {
    window.title = title;
    window.backgroundColor = Colors.transparent.toNative();

    // The taskbar icon is an application property, not a window one. A relative
    // path is an asset path, which is only readable from the bundle the runner
    // copied next to the executable.
    Application.instance.setIcon(_resolveIconPath());
  });

  final windowsProfile = Platform.isWindows
      ? WindowsProfileStartup(
          supportDirectory: getApplicationSupportDirectory,
          migrate: migrateWindowsProfile,
          restart: () async {
            final executable = File(Platform.resolvedExecutable);
            await Process.start(
              executable.path,
              ['--wait-for-instance', ...arguments],
              workingDirectory: executable.parent.path,
              mode: ProcessStartMode.detached,
            );
          },
        )
      : null;

  // The scope that carries the open connection is created by DatabaseStartup,
  // and it is the only one: a second scope above it would own every
  // non-scoped consumer and hand them the un-bootstrapped provider. The lint
  // cannot see through the widget, so the root ProviderScope it asks for is
  // the one mounted below.
  // ignore: riverpod_lint/missing_provider_scope
  runApp(
    DatabaseStartup(
      bootstrap: DatabaseBootstrap(
        supportDirectory: windowsProfile == null
            ? getApplicationSupportDirectory
            : () async {
                final directory = await windowsProfile.prepare();
                // The new runner is waiting on our single-instance mutex.
                // No database or desktop lifecycle has been started yet.
                return directory ?? exit(0);
              },
        defaultBaseDir: AppConfig.defaultBaseDir,
        initializeProfile: initializeDesktopProfile,
      ),
      ready: (_) => MyApp(appVersion: appVersion),
    ),
  );
}

/// Does not mount the normal app or its providers until SQLite is ready.
class DatabaseStartup extends StatefulWidget {
  const DatabaseStartup({
    super.key,
    required this.bootstrap,
    required this.ready,
  });

  final DatabaseBootstrap bootstrap;
  final WidgetBuilder ready;

  @override
  State<DatabaseStartup> createState() => _DatabaseStartupState();
}

class _DatabaseStartupState extends State<DatabaseStartup> {
  late Future<AppDatabase> _opening = _openDatabase();
  bool _revealedFailure = false;

  // A failed retry can complete before FutureBuilder's next frame attaches to
  // it. Handle that interval without changing the future or swallowing the
  // error that FutureBuilder must display.
  Future<AppDatabase> _openDatabase() {
    final opening = widget.bootstrap.open();
    opening.ignore();
    return opening;
  }

  @override
  void dispose() {
    widget.bootstrap.close();
    super.dispose();
  }

  /// Shows the window once per failed attempt, including a sign-in launch.
  void _revealFailedWindow() {
    if (_revealedFailure) return;
    _revealedFailure = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => revealCurrentWindow());
  }

  static String _failureMessage(Object? error) => switch (error) {
    DatabaseOpenException(reason: DatabaseOpenFailure.busy) =>
      'The database is busy. Close any other running instance and try again.',
    DatabaseOpenException(reason: DatabaseOpenFailure.unsupportedSchema) =>
      'This database needs a newer version of $appDisplayName.',
    DatabaseOpenException(reason: DatabaseOpenFailure.corrupt) =>
      'The database could not be read. Existing files have not been reset.',
    _ => 'Check that the application data folder is accessible and try again.',
  };

  @override
  Widget build(BuildContext context) => FutureBuilder<AppDatabase>(
    future: _opening,
    builder: (context, snapshot) {
      if (snapshot.connectionState == ConnectionState.done &&
          snapshot.hasData) {
        return ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(snapshot.requireData),
            ...appsOverrides(),
            ...databasesOverrides(),
            ...cronOverrides(),
            ...supervisorOverrides(),
            ...settingsOverrides(),
            ...hostsOverrides(),
            ...sitesOverrides(),
            ...tunnelsOverrides(),
            ...logsOverrides(),
            ...systemOverrides(),
          ],
          child: Builder(builder: widget.ready),
        );
      }
      final failed =
          snapshot.connectionState == ConnectionState.done && snapshot.hasError;
      if (failed) {
        // A sign-in launch keeps the window hidden for the tray, but nothing
        // here started the tray: without this the error and Retry are never
        // seen.
        _revealFailedWindow();
        return _buildRecovery(_failureMessage(snapshot.error));
      }
      return _buildRecovery(null);
    },
  );

  Widget _buildRecovery(String? message) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: AppTheme.darkTheme,
    builder: VirtualWindowFrameInit(),
    home: Scaffold(
      body: Column(
        children: [
          const AppHeader(),
          Expanded(
            child: Center(
              child: message == null
                  ? const CircularProgressIndicator()
                  : Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('Could not open the local database'),
                          const SizedBox(height: 8),
                          Text(message, textAlign: TextAlign.center),
                          const SizedBox(height: 16),
                          FilledButton(
                            onPressed: () => setState(() {
                              _revealedFailure = false;
                              _opening = _openDatabase();
                            }),
                            child: const Text('Retry'),
                          ),
                        ],
                      ),
                    ),
            ),
          ),
        ],
      ),
    ),
  );
}

/// Resolves [iconPath] to a path the native side can open.
///
/// The Linux resolver already returns an absolute path when it finds an
/// installed icon, but falls back to the bundled asset path, which is relative
/// to `data/flutter_assets` rather than to the working directory.
String _resolveIconPath() {
  final iconPath = Platform.isWindows
      ? 'assets/images/icon.ico'
      : (Platform.isLinux
            ? LinuxDesktopService.resolveIconPath()
            : 'assets/images/icon.png');
  if (File(iconPath).isAbsolute) return iconPath;

  final assetsDir = Directory(
    '${File(Platform.resolvedExecutable).parent.path}'
    '${Platform.pathSeparator}data${Platform.pathSeparator}flutter_assets',
  );
  return '${assetsDir.path}${Platform.pathSeparator}$iconPath';
}

class MyApp extends StatelessWidget {
  final String appVersion;
  const MyApp({super.key, required this.appVersion});

  @override
  Widget build(BuildContext context) {
    // ToastificationWrapper must sit above MaterialApp: it installs the overlay
    // `toastification.show` draws into and lets that call work without being
    // handed a context (see AppDialogs).
    return ToastificationWrapper(
      child: MaterialApp(
        title: '$appDisplayName v$appVersion',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.darkTheme,
        builder: VirtualWindowFrameInit(),
        home: const MainScreen(),
      ),
    );
  }
}

class MainScreen extends ConsumerStatefulWidget {
  const MainScreen({super.key});

  @override
  ConsumerState<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends ConsumerState<MainScreen> {
  @override
  void initState() {
    super.initState();
    // Everything the desktop starts lives in the app composition; this widget
    // only renders the prompt and progress the SSL install asks for.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final bindings = ref.read(desktopBindingsProvider);
      unawaited(
        DesktopStartup(
          initiateSsl: _initiateSsl,
          startTunnels: bindings.startAutoStartTunnels,
          startCliSites: bindings.startAutoStartCliSites,
          startSupervisor: bindings.startAutoStartSupervisor,
          startCron: bindings.startCron,
          isActive: () => mounted,
        ).run(),
      );
    });
  }

  /// Starts the SSL root CA workflow without waiting for it.
  ///
  /// Startup never installs anything privileged on its own: the service asks
  /// through this callback, and a "no" is remembered so the question does not
  /// come back on every launch. Deliberately not awaited: this can wait on a
  /// dialog, and the tunnel, CLI, supervisor and scheduler stages must start
  /// regardless of how long the user takes to answer.
  void _initiateSsl() {
    final ssl = ref.read(sslServiceProvider);
    unawaited(
      ssl.initializeRootCA(
        askPermission: (prompt) => AppDialogs.showPermissionRequest(
          context,
          title: prompt.title,
          message: prompt.message,
          command: prompt.command,
        ),
        onProgress: (progress) {
          // The install outlives any dialog the user may have closed, so a
          // late result must not reach a context that is already gone.
          if (!mounted) return;
          switch (progress.status) {
            case InstallStatus.starting:
              AppDialogs.showInfoToast(context, progress.message);
            case InstallStatus.succeeded:
              AppDialogs.showToast(context, progress.message);
            case InstallStatus.failed:
              AppDialogs.showError(
                context,
                title: 'SSL setup failed',
                message: progress.message,
              );
          }
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Initialize Window Service (Tray, Auto-start, etc.)
    ref.watch(windowServiceProvider);

    // Keep the supervisor and scheduler alive while the app is open.
    ref.watch(supervisorManagerProvider);
    ref.watch(cronSchedulerProvider);

    // Eagerly initialize apps provider for background services auto-start
    ref.watch(appsProvider.future);

    // The SSL-to-webserver effect lives in app composition; watching it here
    // keeps it mounted for the session, exactly where the old listener was.
    ref.watch(sslTransitionEffectProvider);

    final currentTab = ref.watch(navigationProvider);

    return Scaffold(
      body: Column(
        children: [
          const AppHeader(),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                // Narrow the window below this and the sidebar auto-collapses,
                // giving the page content room without horizontal scroll.
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  final collapsed = ref.read(sidebarCollapsedProvider);
                  final next = computeSidebarCollapse(
                    constraints.maxWidth,
                    collapsed,
                  );
                  if (next != collapsed) {
                    ref
                        .read(sidebarCollapsedProvider.notifier)
                        .setCollapsed(next);
                  }
                });
                return Row(
                  children: [
                    const Sidebar(),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: const BorderRadius.only(
                          topLeft: Radius.circular(AppRadius.md),
                          bottomLeft: Radius.circular(AppRadius.md),
                        ),
                        child: _buildPage(currentTab),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPage(NavigationTab tab) {
    switch (tab) {
      case NavigationTab.apps:
        return const AppsPage();
      case NavigationTab.sites:
        return const SitesPage();
      case NavigationTab.logs:
        return const LogsPage();
      case NavigationTab.databases:
        return const DatabasesPage();
      case NavigationTab.tunnels:
        return const TunnelsPage();
      case NavigationTab.supervisor:
        return const SupervisorPage();
      case NavigationTab.cron:
        return const CronPage();
      case NavigationTab.hosts:
        return const HostsPage();
      case NavigationTab.settings:
        return const SettingsPage();
    }
  }
}
