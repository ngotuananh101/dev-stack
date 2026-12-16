import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/app_settings.dart';
import '../../domain/base_directory_migration.dart';
import '../../application/lan_rewrite.dart';
import '../../application/migrate_base_directory.dart';
import '../../application/set_lan_access.dart';
import '../../../../core/services/ssl_bindings.dart';
import '../../domain/settings_gateway.dart';
import 'settings_dependencies.dart';

/// Presentation-facing state and actions for the Settings feature.
///
/// The page imports this module only. It exposes a read-only projection of the
/// stored settings, typed intents for each switch and field, and the
/// orchestration workflows; it deliberately does not re-export the dependency
/// slots, the SQLite store, the SSL adapter, or the Apps/Sites adapters.

/// The read-only projection the Settings page renders.
///
/// [settings] is the live value from the published Settings source.
/// [phpVersions] is the Apps projection bound by composition.
@immutable
final class SettingsView {
  const SettingsView({required this.settings, required this.phpVersions});

  final AppSettings settings;
  final List<PhpVersionOption> phpVersions;

  /// The default PHP app id, when one installed version is marked default.
  String? get defaultPhp =>
      phpVersions.where((option) => option.isDefault).firstOrNull?.appId;
}

/// What the migration action did, so the page can pick its dialog.
enum BaseDirectoryChangeOutcome {
  /// Source missing or migration succeeded: the new directory is persisted.
  changed,

  /// A migration stage threw: the old directory preference is unchanged.
  failed,
}

/// The stored-settings projection.
///
/// It derives from the single live Settings source rather than keeping a
/// second copy, so a switch the page writes is visible to every other consumer
/// and to the next render. The `AsyncValue` shape is the existing Settings
/// notifier's, so the page keeps its loading and error branches unchanged.
final settingsViewProvider = Provider<AsyncValue<SettingsView>>((ref) {
  final source = ref.watch(settingsSourceProvider);
  final phpVersions = ref.watch(phpVersionsProvider);
  return source.whenData(
    (settings) => SettingsView(settings: settings, phpVersions: phpVersions),
  );
});

/// Coordinates the Settings workflows used by presentation.
///
/// It reads the dependency slots from the composition and never reaches for a
/// concrete adapter. The page keeps its dialogs, its busy flag and its mounted
/// checks; this class owns the ordering and the persistence.
class SettingsController {
  SettingsController(
    this._gateway,
    this._migration,
    this._lan,
    this._appRestart,
  );

  final SettingsGateway _gateway;
  final MigrateBaseDirectory _migration;
  final LanWebserverRewrite _lan;
  final SettingsAppRestart _appRestart;

  Future<void> updateSiteTemplate(String value) =>
      _gateway.update(siteTemplate: value);

  Future<void> setMinimizeToTray(bool value) =>
      _gateway.update(minimizeToTray: value);

  Future<void> setAutoStartWithWindows(bool value) =>
      _gateway.update(autoStartWithWindows: value);

  Future<void> setAllowInsecureSsl(bool value) =>
      _gateway.update(allowInsecureSsl: value);

  Future<void> setDefaultPhp(String appId) => _lan.changeDefaultPhp(appId);

  /// Persists Allow LAN Access, rewrites global and per-site configuration
  /// without restarting, then restarts the running webservers once.
  ///
  /// [isActive] is the page's mounted check: it is consulted after every await
  /// so a disposed page never starts the next stage, and a throwing stage
  /// propagates without restarting anything.
  Future<void> setAllowLanAccess(
    bool enabled, {
    required bool Function() isActive,
  }) {
    return SetLanAccess(
      persist: (value) => _gateway.update(allowLanAccess: value),
      rewriteGlobalConfigs: _lan.rewriteGlobalConfigs,
      rewriteSiteConfigs: _lan.rewriteSiteConfigs,
      restartRunningWebservers: _lan.restartRunningWebservers,
    )(enabled, isActive: isActive);
  }

  /// Migrates the tree from [oldDir] to [newDir] and, on success (or when the
  /// source is missing), persists the new base directory.
  ///
  /// A failed migration leaves the stored preference untouched, matching the
  /// page's previous "base directory was NOT changed" guarantee.
  Future<BaseDirectoryChangeOutcome> changeBaseDirectory(
    String oldDir,
    String newDir,
  ) async {
    final status = await _migration(oldDir, newDir);
    if (status == BaseDirectoryMigrationStatus.failed) {
      return BaseDirectoryChangeOutcome.failed;
    }
    await _gateway.update(baseDir: newDir);
    return BaseDirectoryChangeOutcome.changed;
  }

  /// Stops the managed services before a restart tears the process down.
  ///
  /// Best effort: the page still dismisses its dialog and exits even when this
  /// throws, because leaving detached webservers behind is worse than an
  /// unreported stop failure.
  Future<void> stopServicesForRestart() => _appRestart.stopServices();

  /// Exits the process. Behind the controller so the page never calls
  /// `dart:io` and tests can observe the request instead of ending the run.
  void exitForRestart() => _appRestart.exit(0);
}

final settingsControllerProvider = Provider<SettingsController>((ref) {
  return SettingsController(
    ref.watch(settingsGatewayProvider),
    ref.watch(migrateBaseDirectoryProvider),
    ref.watch(lanWebserverRewriteProvider),
    ref.watch(settingsAppRestartProvider),
  );
});

/// The certificate status the Settings page renders.
///
/// It is a projection over the dependency slots only: the install/uninstall
/// actions take their prompt and progress callbacks from the page, so the page
/// never imports the SSL adapter.
@immutable
final class SslStatusView {
  const SslStatusView({
    required this.installed,
    required this.loading,
    required this.failed,
    required this.actions,
  });

  /// The stored and observed certificate flag.
  final bool installed;

  /// Whether the first Settings read is still pending.
  final bool loading;

  /// Whether the last privileged action left the adapter in an error state.
  final bool failed;

  final SslActions actions;
}

final sslStatusProvider = Provider<SslStatusView>((ref) {
  // The runtime status the old page observed: a failed action is an error
  // frame even when the stored preference still says installed, and a later
  // successful action replaces it with the new bool.
  final runtime = ref.watch(sslRuntimeStatusProvider);
  final sslActions = ref.watch(sslActionsProvider);
  return SslStatusView(
    installed: runtime.value ?? false,
    loading: runtime.isLoading && !runtime.hasValue && !runtime.hasError,
    failed: runtime.hasError,
    actions: sslActions,
  );
});
