import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:path/path.dart' as p;

import '../../core/database/app_database_provider.dart';
import '../../core/services/log_service.dart';
import '../../core/services/ssl_bindings.dart';
import '../../features/apps/data/app_installer_service.dart';
import '../../features/apps/data/apps_provider.dart';
import '../../features/apps/domain/app_model.dart';
import '../../features/hosts/presentation/providers/hosts_dependencies.dart';
import '../../features/settings/data/settings_provider.dart';
import '../../features/sites/application/site_cli_startup.dart';
import '../../features/sites/application/site_mutation_workflow.dart';
import '../../features/sites/data/cli_process_manager.dart';
import '../../features/sites/data/site_editor_files_adapter.dart';
import '../../features/sites/data/site_file_adapter.dart';
import '../../features/sites/data/site_folder_adapter.dart';
import '../../features/sites/data/site_runtime_adapter.dart';
import '../../features/sites/data/sqlite_sites_store.dart';
import '../../features/sites/domain/site_editor_files.dart';
import '../../features/sites/domain/site_effects.dart';
import '../../features/sites/domain/site_folders.dart';
import '../../features/sites/domain/site_model.dart';
import '../../features/sites/domain/site_php_option.dart';
import '../../features/sites/domain/site_runtime.dart';
import '../../features/sites/domain/site_store.dart';
import '../../features/sites/domain/site_webserver_availability.dart';
import '../../features/sites/presentation/providers/sites_controller.dart';
import '../../features/sites/presentation/providers/sites_dependencies.dart';
import '../../features/tunnels/domain/tunnel_model.dart';
import '../../features/tunnels/presentation/providers/tunnels_controller.dart';
import '../../features/tunnels/presentation/providers/tunnels_dependencies.dart';

/// Binds the Sites dependency slots to the existing infrastructure.
///
/// One root database, one SSL adapter, one Apps notifier, one managed-hosts
/// capability and one CLI process manager serve every Sites caller, so the
/// workflow, the desktop lifecycle and the UI all address the same instances.
///
/// A test may pass a [store], [files], [editorFiles], [cli], [log] and/or
/// [runtime] to script outcomes without a database or temporary files; the
/// typed read projections ([phpOptions], [webserverAvailability], [template],
/// [folders]) and the Tunnels site-domain projection ([tunnelSiteDomains]) can
/// be scripted the same way. Production leaves them null.
List<Override> sitesOverrides({
  SiteStore? store,
  SiteFileEffects? files,
  SiteEditorFiles? editorFiles,
  SiteCliLifecycle? cli,
  SiteLogSink? log,
  SiteRuntime? runtime,
  AsyncValue<List<SitePhpOption>>? phpOptions,
  SiteWebserverAvailability? webserverAvailability,
  AsyncValue<String>? template,
  SiteFolderGateway? folders,
  AsyncValue<List<String>>? tunnelSiteDomains,
}) => [
  siteStoreProvider.overrideWith((ref) {
    return store ?? SqliteSitesStore(ref.watch(appDatabaseProvider));
  }),
  siteFileEffectsProvider.overrideWith((ref) {
    return files ??
        SiteFileAdapter(
          ssl: ref.watch(sslServiceProvider),
          readAllowLanAccess: () async =>
              (await ref.read(settingsProvider.future)).allowLanAccess,
        );
  }),
  // Bound over the same SSL service and path helpers as the vhost adapter.
  // The adapter resolves the service lazily, so binding this slot never reads
  // or starts a certificate operation during composition.
  siteEditorFilesProvider.overrideWith((ref) {
    return editorFiles ??
        SiteEditorFilesAdapter(ssl: () => ref.read(sslServiceProvider));
  }),
  siteCliLifecycleProvider.overrideWith(
    (ref) => cli ?? _CliLifecycleAdapter(ref.watch(cliProcessManagerProvider)),
  ),
  siteLogSinkProvider.overrideWith((ref) {
    final logger = ref.watch(logServiceProvider);
    return log ??
        SiteLogSink(
          warning: (message) => logger.warning(message),
          error: (message) => logger.error(message),
        );
  }),
  // The Sites-owned runtime over the one root CLI process manager. The PHP
  // directory is resolved through Apps at terminal-open time, so composition
  // never reads the Apps catalog up front (and a stale notifier cannot leak).
  siteRuntimeProvider.overrideWith((ref) {
    return runtime ??
        SiteRuntimeAdapter(
          manager: ref.watch(cliProcessManagerProvider),
          phpDirFor: (site) => _phpDirFor(ref.read(appsProvider).value, site),
        );
  }),
  // The startup workflow shares the store, CLI lifecycle and log sink slots.
  // It is read only by the desktop lifecycle, so mounting the Sites UI cannot
  // start a process.
  siteCliStartupProvider.overrideWith(
    (ref) => SiteCliStartup(
      store: ref.watch(siteStoreProvider),
      cli: ref.watch(siteCliLifecycleProvider),
      log: ref.watch(siteLogSinkProvider),
    ),
  ),
  // The Sites-owned managed-hosts contract is adapted over the Hosts
  // capability. The adapter supplies the markers and file access; the workflow
  // supplies the `127.0.0.1 <domain>` lines.
  siteManagedHostsProvider.overrideWith((ref) {
    final block = ref.watch(hostsManagedBlockProvider);
    return block.update;
  }),
  // The installable PHP versions the Sites forms offer. Projecting here keeps
  // the Apps catalog (and its installation state) out of Sites presentation;
  // the `AsyncValue` shape preserves the forms' loading/error rendering.
  sitePhpOptionsSourceProvider.overrideWith((ref) {
    return phpOptions ??
        ref
            .watch(appsProvider)
            .whenData(
              (apps) => [
                for (final app in apps)
                  if (app.isInstalled && app.groupName == 'php')
                    SitePhpOption(
                      appId: app.appId,
                      name: app.name,
                      isDefault: app.isDefault,
                    ),
              ],
            );
  }),
  // Which webserver families are installed, from the same Apps catalog. The
  // case-insensitive id match is the existing Logs-tab rule; a loading or
  // failed catalog yields none, so the tab keeps showing every log (the
  // previous `value ?? []` behavior).
  siteWebserverAvailabilitySourceProvider.overrideWith((ref) {
    if (webserverAvailability != null) return webserverAvailability;
    final apps = ref.watch(appsProvider).value ?? const <AppModel>[];
    bool installed(String family) => apps.any(
      (app) => app.isInstalled && app.appId.toLowerCase().contains(family),
    );
    return (
      nginx: installed('nginx'),
      apache: installed('apache'),
      caddy: installed('caddy'),
    );
  }),
  // The stored domain template the batch-create flow snapshots before the
  // picker. Keeping the `AsyncValue` means the page still skips while Settings
  // has not loaded.
  siteTemplateSourceProvider.overrideWith((ref) {
    return template ??
        ref
            .watch(settingsProvider)
            .whenData((settings) => settings.siteTemplate);
  }),
  siteFolderGatewayProvider.overrideWith(
    (ref) => folders ?? const SiteFolderAdapter(),
  ),
  // The Tunnels-owned projection over the same live Sites list. The create
  // modal reads Tunnels wiring; it never reaches into Sites providers.
  tunnelSiteDomainOptionsSourceProvider.overrideWith((ref) {
    return tunnelSiteDomains ??
        projectTunnelSiteDomains(ref.watch(sitesProvider));
  }),
  // The Sites Share dialog consumes the one Tunnels projection through these
  // Sites-owned sources. They reuse the same list and session providers as
  // Tunnels UI, without creating a second session registry.
  siteTunnelListProvider.overrideWith(
    (ref) => ref.watch(tunnelsStreamProvider),
  ),
  siteTunnelSessionsProvider.overrideWith(
    (ref) => ref.watch(tunnelSessionsProvider),
  ),
  // The dialog's actions over the one Tunnels runtime and session notifier.
  // Save returns the persisted row; refresh re-reads the same list provider.
  siteTunnelActionsProvider.overrideWith((ref) {
    final runtime = ref.watch(tunnelRuntimeProvider);
    return _SiteTunnelActions(
      saveTunnel: runtime.saveTunnel,
      // Force-read immediately, like the predecessor `ref.refresh`: the quick
      // flow expects the list rebuilt before start, not on a later frame.
      // ignore: unused_result
      refreshTunnels: () => ref.refresh(tunnelsStreamProvider),
      startTunnel: (tunnel) =>
          ref.read(tunnelSessionsProvider.notifier).start(tunnel),
      stopTunnel: (tunnelId) =>
          ref.read(tunnelSessionsProvider.notifier).stop(tunnelId),
      cancelTunnelStart: (tunnelId) =>
          ref.read(tunnelSessionsProvider.notifier).cancelStart(tunnelId),
    );
  }),
  siteMutationWorkflowProvider.overrideWith((ref) {
    return SiteMutationWorkflow(
      store: ref.watch(siteStoreProvider),
      files: ref.watch(siteFileEffectsProvider),
      cli: ref.watch(siteCliLifecycleProvider),
      log: ref.watch(siteLogSinkProvider),
      updateManagedHosts: ref.watch(siteManagedHostsProvider),
      publishSites: (sites) => ref.read(sitesProvider.notifier).publish(sites),
      reloadWebservers: () async {
        // Resolve the notifier inside the restart, as the original code did:
        // `app_settings_modal` can invalidate `appsProvider`, so a notifier
        // captured at composition time could be stale by the time a restart
        // runs. The selection is the existing one: every installed
        // nginx/Apache/Caddy app, in list order. `rethrowOnError` keeps a
        // failed reload from masquerading as success — config changes would
        // otherwise silently not take effect.
        final appsNotifier = ref.read(appsProvider.notifier);
        final installed = ref.read(appsProvider).value ?? [];
        final webservers = installed
            .where(
              (a) =>
                  a.isInstalled &&
                  (a.appId.contains('nginx') ||
                      a.appId.contains('apache') ||
                      a.appId.contains('caddy')),
            )
            .toList();
        for (final ws in webservers) {
          await appsNotifier.restartService(ws, rethrowOnError: true);
        }
      },
      phpPortFor: AppInstallerService.phpPortFor,
    );
  }),
];

/// The PHP `bin` directory for a PHP site's selected version.
///
/// Matches the previous row behavior: prefer the installed app whose id
/// contains the version, else the first installed PHP app; a missing
/// [AppModel.cliFilePath] yields no directory. Resolved at open time because the
/// Apps catalog is invalidated by Settings changes.
String? _phpDirFor(List<AppModel>? apps, SiteModel site) {
  if (site.siteType != 'php' || site.phpVersion == null) return null;
  final phpApps =
      apps?.where((a) => a.isInstalled && a.groupName == 'php').toList() ??
      const <AppModel>[];
  if (phpApps.isEmpty) return null;
  final app = phpApps.firstWhere(
    (a) => a.appId.contains(site.phpVersion!),
    orElse: () => phpApps.first,
  );
  final cliFilePath = app.cliFilePath;
  return cliFilePath == null ? null : p.dirname(cliFilePath);
}

/// Adapts the one CLI process manager to the Sites-owned lifecycle contract.
final class _CliLifecycleAdapter implements SiteCliLifecycle {
  const _CliLifecycleAdapter(this._manager);

  final CliProcessManager _manager;

  @override
  Future<bool> startSite(SiteModel site) => _manager.startSite(site);

  @override
  Future<bool> restartSite(SiteModel site) => _manager.restartSite(site);

  @override
  Future<bool> stopSite(int siteId) => _manager.stopSite(siteId);
}

/// Adapts the Tunnels runtime and session notifier to the Sites-owned actions.
final class _SiteTunnelActions implements SiteTunnelActions {
  const _SiteTunnelActions({
    required this.saveTunnel,
    required this.refreshTunnels,
    required this.startTunnel,
    required this.stopTunnel,
    required this.cancelTunnelStart,
  });

  final Future<TunnelModel> Function(TunnelModel) saveTunnel;
  final void Function() refreshTunnels;
  final Future<void> Function(TunnelModel) startTunnel;
  final Future<void> Function(int) stopTunnel;
  final Future<void> Function(int) cancelTunnelStart;

  @override
  Future<TunnelModel> save(TunnelModel tunnel) => saveTunnel(tunnel);

  @override
  void refresh() => refreshTunnels();

  @override
  Future<void> start(TunnelModel tunnel) => startTunnel(tunnel);

  @override
  Future<void> stop(int tunnelId) => stopTunnel(tunnelId);

  @override
  Future<void> cancelStart(int tunnelId) => cancelTunnelStart(tunnelId);
}
