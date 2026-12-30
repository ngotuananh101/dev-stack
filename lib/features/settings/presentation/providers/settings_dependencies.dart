import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/services/ssl_preference.dart';
import '../../application/base_directory_ports.dart';
import '../../application/lan_rewrite.dart';
import '../../application/migrate_base_directory.dart';
import '../../application/settings_log.dart';
import '../../domain/app_settings.dart';
import '../../domain/settings_gateway.dart';

/// Dependency slots for the Settings feature.
///
/// The slots name only domain/application contracts (plus the plain SSL value
/// types core owns): no SQLite store, SSL adapter, filesystem or process runner
/// appears here. Composition binds them (see
/// `lib/app/providers/desktop_bindings.dart`) once, over the same Settings
/// source and the same root database the rest of the app observes.
///
/// Presentation pages and widgets must not import this module; they use
/// `settings_controller.dart`, which exposes projections and actions without
/// re-exporting the slots.

/// One PHP version the Default PHP dropdown can offer.
@immutable
final class PhpVersionOption {
  const PhpVersionOption({required this.appId, required this.isDefault});

  final String appId;
  final bool isDefault;
}

/// The stored settings state, published by the single Settings source.
///
/// It mirrors the existing notifier's `AsyncValue` so the page can keep its
/// loading and error branches without reaching into the data layer.
final settingsSourceProvider = Provider<AsyncValue<AppSettings>>((ref) {
  throw StateError(
    'settingsSourceProvider must be bound by the app composition '
    '(settingsOverrides).',
  );
});

/// Installed PHP versions for the Default PHP dropdown.
final phpVersionsProvider = Provider<List<PhpVersionOption>>((ref) {
  throw StateError(
    'phpVersionsProvider must be bound by the app composition '
    '(settingsOverrides).',
  );
});

/// Persists settings fields through the one published Settings source.
final settingsGatewayProvider = Provider<SettingsGateway>((ref) {
  throw StateError(
    'settingsGatewayProvider must be bound by the app composition '
    '(settingsOverrides).',
  );
});

/// Rewrites stored metadata paths. Production binds this to one SQLite
/// transaction spanning both metadata stores, so a second-write failure never
/// commits the first.
typedef SettingsPathRewriter = Future<void> Function(
  String oldDir,
  String newDir,
);

final settingsPathRewriterProvider = Provider<SettingsPathRewriter>((ref) {
  throw StateError(
    'settingsPathRewriterProvider must be bound by the app composition '
    '(settingsOverrides).',
  );
});

/// The filesystem copy/config rewrite slot.
final baseDirectoryFilesProvider = Provider<BaseDirectoryFiles>((ref) {
  throw StateError(
    'baseDirectoryFilesProvider must be bound by the app composition '
    '(settingsOverrides).',
  );
});

/// The process-environment rewrite slot.
final baseDirectoryEnvironmentProvider = Provider<BaseDirectoryEnvironment>((
  ref,
) {
  throw StateError(
    'baseDirectoryEnvironmentProvider must be bound by the app composition '
    '(settingsOverrides).',
  );
});

/// The LAN webserver and PHP-default capabilities.
final lanWebserverRewriteProvider = Provider<LanWebserverRewrite>((ref) {
  throw StateError(
    'lanWebserverRewriteProvider must be bound by the app composition '
    '(settingsOverrides).',
  );
});

/// The log sinks the migration workflow reports through.
final settingsLogProvider = Provider<SettingsLog>((ref) {
  throw StateError(
    'settingsLogProvider must be bound by the app composition '
    '(settingsOverrides).',
  );
});

/// The live certificate outcome, including failures that do not change the
/// stored preference.
final sslCertificateStatusProvider = Provider<AsyncValue<bool>>((ref) {
  throw StateError(
    'sslCertificateStatusProvider must be bound by the app composition '
    '(settingsOverrides).',
  );
});

/// The privileged certificate actions the Settings page triggers.
///
/// It carries the plain core SSL value types, so the page can render prompts
/// and progress without importing the SSL adapter.
final class SslActions {
  const SslActions({
    required this.install,
    required this.uninstall,
    required this.hasError,
    required this.begin,
  });

  final Future<void> Function({
    required Future<bool> Function(SslInstallPrompt prompt) askPermission,
    required void Function(SslInstallProgress progress) onProgress,
  })
  install;

  final Future<void> Function() uninstall;

  /// Whether the last privileged action left the adapter in an error state.
  final bool Function() hasError;

  /// Forgets the previous action's outcome at the start of a new action, so a
  /// failure that did not change the stored flag cannot be reported after a
  /// later success.
  final void Function() begin;
}

final sslActionsProvider = Provider<SslActions>((ref) {
  throw StateError(
    'sslActionsProvider must be bound by the app composition '
    '(settingsOverrides).',
  );
});

/// The process teardown behind "Restart Now".
///
/// The confirmation dialog and the ordering (stop, dismiss, exit) stay in the
/// page; composition supplies the manager and the process exit.
final class SettingsAppRestart {
  const SettingsAppRestart({required this.stopServices, required this.exit});

  final Future<void> Function() stopServices;
  final void Function(int code) exit;
}

final settingsAppRestartProvider = Provider<SettingsAppRestart>((ref) {
  throw StateError(
    'settingsAppRestartProvider must be bound by the app composition '
    '(settingsOverrides).',
  );
});

/// The base-directory migration workflow over the bound adapters.
///
/// Wiring only: it reads the slots and passes plain callbacks on, so the
/// workflow itself has no provider dependency.
final migrateBaseDirectoryProvider = Provider<MigrateBaseDirectory>((ref) {
  final log = ref.watch(settingsLogProvider);
  return MigrateBaseDirectory(
    files: ref.watch(baseDirectoryFilesProvider),
    environment: ref.watch(baseDirectoryEnvironmentProvider),
    rewriteStoredPaths: ref.watch(settingsPathRewriterProvider),
    logInfo: log.info,
    logError: log.error,
  );
});
