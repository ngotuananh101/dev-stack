import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/utils/batch_models.dart';
import '../../application/site_batch_creation.dart';
import '../../application/site_mutation_workflow.dart';
import '../../domain/batch_models.dart';
import '../../domain/site_editor_files.dart';
import '../../domain/site_folders.dart';
import '../../domain/site_model.dart';
import '../../domain/site_php_option.dart';
import '../../domain/site_runtime.dart';
import '../../domain/site_store.dart';
import '../../domain/site_webserver_availability.dart';
import '../../../tunnels/domain/tunnel_model.dart';
import '../../../tunnels/domain/tunnel_session.dart';
import 'sites_dependencies.dart';

/// Presentation-facing state and actions for the Sites feature.
///
/// Widgets import this module only. It publishes the single Sites list, the
/// typed read projections the pages and forms render, and the mutation and
/// editor intents. It deliberately does not re-export the dependency slots:
/// the store, workflow, adapters and composition projections are bound once by
/// `sitesOverrides`.

/// The Sites-owned runtime slot widgets read.
///
/// It is not a concrete manager: composition binds it to the adapter over the
/// one root process manager (see `sitesOverrides`). Declaring the slot in this
/// module, rather than re-exporting the dependency wiring, is what lets the
/// table and logs widgets depend on a typed runtime instead of the process
/// implementation. It throws when unbound, like the other reviewed slots.
final siteRuntimeProvider = Provider<SiteRuntime>((ref) {
  throw StateError(
    'siteRuntimeProvider must be bound by the app composition (sitesOverrides).',
  );
});

/// The reactive tunnel state the Share dialog renders.
///
/// The dialog lives in Sites, so it consumes a Sites-owned view over the one
/// Tunnels projection instead of importing that feature's data or private
/// provider wiring. Composition binds it to the existing
/// `tunnelsStreamProvider` and `tunnelSessionsProvider` — the same notifier
/// the desktop startup uses, not a second subscription.
typedef SiteTunnelView = ({
  AsyncValue<List<TunnelModel>> tunnels,
  Map<int, TunnelSession> sessions,
});

/// Read-only tunnel state for the Sites Share dialog.
final siteTunnelViewProvider = Provider<SiteTunnelView>((ref) {
  return (
    tunnels: ref.watch(siteTunnelListProvider),
    sessions: ref.watch(siteTunnelSessionsProvider),
  );
});

/// The reactive tunnel list the Share dialog renders.
///
/// Composition binds it to the one Tunnels list provider; the dialog never
/// imports Tunnels data or private provider wiring.
final siteTunnelListProvider = Provider<AsyncValue<List<TunnelModel>>>((ref) {
  throw StateError(
    'siteTunnelListProvider must be bound by the app composition '
    '(sitesOverrides).',
  );
});

/// The per-tunnel session projection the Share dialog renders.
///
/// Composition binds it to the one Tunnels session notifier the desktop
/// startup already watches, not a second subscription.
final siteTunnelSessionsProvider =
    Provider<Map<int, TunnelSession>>((ref) {
      throw StateError(
        'siteTunnelSessionsProvider must be bound by the app composition '
        '(sitesOverrides).',
      );
    });

/// The tunnel actions the Sites Share dialog sends.
///
/// [save] persists a target (the manager mutates and returns the row),
/// [refresh] re-reads the persisted list, and start/stop/cancel stay distinct.
/// Composition binds them over the one Tunnels manager and session notifier.
abstract interface class SiteTunnelActions {
  Future<TunnelModel> save(TunnelModel tunnel);
  void refresh();
  Future<void> start(TunnelModel tunnel);
  Future<void> stop(int tunnelId);
  Future<void> cancelStart(int tunnelId);
}

/// Mutation intents for the Sites Share dialog.
final siteTunnelActionsProvider = Provider<SiteTunnelActions>((ref) {
  throw StateError(
    'siteTunnelActionsProvider must be bound by the app composition '
    '(sitesOverrides).',
  );
});

/// The set of CLI site ids with a process of their own, following the runtime's
/// status stream.
///
/// The stream emits the id that changed, not what changed, so a widget cannot
/// watch it directly — a start and a stop of the same site emit the same value.
/// This holds a derived set so the table rebuilds when a process starts or
/// stops.
///
/// Rows still read [SiteRuntime.isSiteRunning] synchronously to decide their
/// Start/Stop action. That is deliberate: on the first frame after CLI
/// auto-start the stream has not emitted yet, so seeding rows from this set
/// would wrongly show Start until the next status event. The set is an
/// invalidation signal, not the render source.
final cliRunningSitesProvider =
    NotifierProvider<CliRunningSitesNotifier, Set<int>>(
      CliRunningSitesNotifier.new,
    );

class CliRunningSitesNotifier extends Notifier<Set<int>> {
  late SiteRuntime _runtime;
  StreamSubscription<int>? _subscription;

  @override
  Set<int> build() {
    _runtime = ref.watch(siteRuntimeProvider);
    _subscription = _runtime.statusStream.listen(_syncFrom);
    ref.onDispose(() {
      _subscription?.cancel();
      _subscription = null;
    });
    return const {};
  }

  void _syncFrom(int siteId) {
    final next = {...state};
    if (_runtime.isSiteRunning(siteId)) {
      next.add(siteId);
    } else {
      next.remove(siteId);
    }
    state = next;
  }
}

/// Installed PHP apps for the Sites forms.
final sitePhpOptionsProvider = Provider<AsyncValue<List<SitePhpOption>>>((ref) {
  return ref.watch(sitePhpOptionsSourceProvider);
});

/// Which webserver families are installed, for the Logs tab.
final siteWebserverAvailabilityViewProvider =
    Provider<SiteWebserverAvailability>((ref) {
      return ref.watch(siteWebserverAvailabilitySourceProvider);
    });

/// The stored domain template the batch-create flow snapshots.
final siteTemplateViewProvider = Provider<AsyncValue<String>>((ref) {
  return ref.watch(siteTemplateSourceProvider);
});

/// The single Sites list, with the mutation and editor intents.
///
/// It replaces the former generated Sites notifier. It keeps the same
/// auto-dispose lifetime, the same `build()` snapshot from the one store and
/// the same `publish()` entry point the bound mutation workflow calls, so the
/// list is still the only published Sites state.
final sitesProvider = AsyncNotifierProvider<SitesController, List<SiteModel>>(
  SitesController.new,
  isAutoDispose: true,
);

class SitesController extends AsyncNotifier<List<SiteModel>> {
  /// The store slot bound by composition, never a second SQLite binding.
  SiteStore get _store => ref.read(siteStoreProvider);

  /// The workflow slot bound by composition, never a second SQLite binding.
  SiteMutationWorkflow get _workflow => ref.read(siteMutationWorkflowProvider);

  /// The editor-file slot bound by composition, never a second file adapter.
  SiteEditorFiles get _editorFiles => ref.read(siteEditorFilesProvider);

  @override
  Future<List<SiteModel>> build() async {
    // CLI auto-start does not belong here: this provider is auto-disposed and
    // only builds when the Sites UI opens, so starting from `build()` left the
    // dev servers down (and their vhosts answering 502) until the tab was
    // visited. The boot path calls `startAutoStartCliSites` instead.
    return _store.list();
  }

  /// Publishes the stored rows after a workflow mutation. Called by the
  /// composition wiring of the workflow, which owns the same table.
  void publish(List<SiteModel> sites) => state = AsyncValue.data(sites);

  // --- File Management for Edit Modal ---
  //
  // Thin delegates over [SiteEditorFiles]: the adapter owns paths, domain
  // re-validation, certificate access and log decoding. The restart stays
  // here, after a successful write, through the same coalesced workflow path.

  /// The absolute path of an editable vhost config file.
  String configPath(String type, String domain) =>
      _editorFiles.configPath(type, domain);

  Future<Map<String, String>> getConfigs(SiteModel site) =>
      _editorFiles.getConfigs(site);

  /// Reads one config with the editor's disk-load semantics.
  Future<SiteConfigFile> readConfig(SiteModel site, String type) =>
      _editorFiles.readConfig(site, type);

  Future<void> saveConfig(SiteModel site, String type, String content) async {
    await _editorFiles.writeConfig(site, type, content);
    await _workflow.restartWebserversCoalesced();
  }

  Future<Map<String, String>> getSslFiles(SiteModel site) =>
      _editorFiles.getSslFiles(site);

  Future<void> saveSslFile(SiteModel site, String type, String content) async {
    await _editorFiles.writeSslFile(site, type, content);
    await _workflow.restartWebserversCoalesced();
  }

  /// Reads the tail of a single site log.
  Future<String> getLogContent(
    SiteModel site,
    String logId, {
    int lines = 100,
  }) => _editorFiles.getLogContent(site, logId, lines: lines);

  // --- Batch create ---

  /// Lists the direct subfolders of a directory the user picked.
  List<SiteFolder> listDirectSubfolders(String path) =>
      ref.read(siteFolderGatewayProvider).listDirectSubfolders(path);

  /// Whether a typed root directory exists, for the form validators.
  bool directoryExists(String path) =>
      ref.read(siteFolderGatewayProvider).directoryExists(path);

  /// Adds one site per folder with the existing defaults.
  Future<BatchResult> createSitesFromFolders({
    required List<SiteFolder> folders,
    required String template,
    void Function(BatchProgress)? onProgress,
    CancelToken? cancel,
  }) {
    final phpOptions =
        ref.read(sitePhpOptionsSourceProvider).value ?? const <SitePhpOption>[];
    return addSitesBatch(
      buildBatchSiteSpecs(
        folders: folders,
        template: template,
        phpAppId: defaultBatchPhpAppId(phpOptions),
      ),
      onProgress: onProgress,
      cancel: cancel,
    );
  }

  // --- Mutations delegated to the application workflow ---

  Future<void> addSite({
    required String domain,
    required String rootDir,
    required String siteType,
    String? phpAppId,
    String? proxyTarget,
    String? command,
    int? port,
    bool autoStart = false,
    required bool useSsl,
    bool restartWebserver = true,
  }) => _workflow.addSite(
    domain: domain,
    rootDir: rootDir,
    siteType: siteType,
    phpAppId: phpAppId,
    proxyTarget: proxyTarget,
    command: command,
    port: port,
    autoStart: autoStart,
    useSsl: useSsl,
    restartWebserver: restartWebserver,
  );

  Future<BatchResult> addSitesBatch(
    List<BatchSiteSpec> specs, {
    void Function(BatchProgress)? onProgress,
    CancelToken? cancel,
  }) => _workflow.addSitesBatch(specs, onProgress: onProgress, cancel: cancel);

  Future<void> updateSite({
    required int id,
    required String domain,
    required String rootDir,
    required String siteType,
    String? phpAppId,
    String? proxyTarget,
    String? command,
    int? port,
    bool autoStart = false,
    required bool useSsl,
  }) => _workflow.updateSite(
    id: id,
    domain: domain,
    rootDir: rootDir,
    siteType: siteType,
    phpAppId: phpAppId,
    proxyTarget: proxyTarget,
    command: command,
    port: port,
    autoStart: autoStart,
    useSsl: useSsl,
  );

  Future<void> deleteSite(int id, {bool restartWebserver = true}) =>
      _workflow.deleteSite(id, restartWebserver: restartWebserver);

  Future<BatchResult> deleteSitesBatch(
    List<int> ids, {
    void Function(BatchProgress)? onProgress,
    CancelToken? cancel,
  }) => _workflow.deleteSitesBatch(ids, onProgress: onProgress, cancel: cancel);

  Future<void> regenerateSsl(SiteModel site) => _workflow.regenerateSsl(site);

  /// Rewrites every generated site vhost using the current settings and then
  /// restarts installed webservers once. Used when the LAN bind policy changes.
  Future<void> regenerateAllVhosts({bool restartWebserver = true}) =>
      _workflow.regenerateAllVhosts(restartWebserver: restartWebserver);

  Future<void> restartWebservers() => _workflow.restartWebserversCoalesced();
}
