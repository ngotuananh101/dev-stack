import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/pyenv_build_deps.dart';
import '../../../core/services/ssl_preference.dart';
import '../domain/pyenv.dart';
import 'pyenv_provider.dart';

/// Adapts the pyenv data notifier to the typed version-management port.
///
/// The notifier is resolved at call time, so an invalidation elsewhere never
/// leaves a stale notifier behind. Executable resolution, environment variables
/// and process execution stay in the notifier.
final class AppPyenvAdapter implements AppPyenv {
  const AppPyenvAdapter(this._ref);

  final Ref _ref;

  Pyenv get _pyenv => _ref.read(pyenvProvider.notifier);

  @override
  Future<AppPyenvState> readState() async {
    final state = await _ref.read(pyenvProvider.future);
    return AppPyenvState(
      installedVersions: state.installedVersions,
      activeVersion: state.activeVersion,
    );
  }

  @override
  Future<List<String>> getInstallableVersions() =>
      _pyenv.getInstallableVersions();

  @override
  Future<void> installVersion(String version) => _pyenv.installVersion(version);

  @override
  Future<void> uninstallVersion(String version) =>
      _pyenv.uninstallVersion(version);

  @override
  Future<void> globalVersion(String version) => _pyenv.globalVersion(version);
}

/// Adapts [PyenvBuildDeps] to the typed build-dependency gate.
///
/// The gate runs the same decision/install sequence; the only addition is the
/// abandonment path. When the caller answers `false` because its dialog is
/// gone, the core `declines.decline(...)` write inside
/// [PyenvBuildDeps.ensureBuildDeps] must be prevented — the user never declined.
/// So a before-check runs first: if the caller says it can no longer ask, this
/// throws [PyenvPromptAbandoned] and never calls `ensureBuildDeps` at all.
final class AppPyenvBuildGateAdapter implements AppPyenvBuildGate {
  const AppPyenvBuildGateAdapter({
    required this.canAsk,
    required this.buildDeps,
  });

  /// Whether the dialog is still mounted and its context usable.
  final bool Function() canAsk;

  /// The Linux package gate; injectable so tests avoid the system.
  final PyenvBuildDeps Function() buildDeps;

  @override
  Future<bool> ensure({
    required Future<bool> Function(AppPyenvInstallPrompt prompt) askPermission,
    void Function(AppPyenvInstallProgress progress)? onProgress,
  }) {
    if (!canAsk()) throw const PyenvPromptAbandoned();
    return buildDeps().ensureBeforeInstall(
      askPermission: (SslInstallPrompt prompt) async {
        // The dialog may have been disposed while the gate was probing.
        if (!canAsk()) throw const PyenvPromptAbandoned();
        return askPermission(
          AppPyenvInstallPrompt(
            title: prompt.title,
            message: prompt.message,
            command: prompt.command,
          ),
        );
      },
      onProgress: onProgress == null
          ? null
          : (SslInstallProgress progress) => onProgress(
              AppPyenvInstallProgress(
                status: _statusOf(progress.status),
                message: progress.message,
              ),
            ),
    );
  }

  static AppPyenvInstallStatus _statusOf(InstallStatus status) {
    switch (status) {
      case InstallStatus.starting:
        return AppPyenvInstallStatus.starting;
      case InstallStatus.succeeded:
        return AppPyenvInstallStatus.succeeded;
      case InstallStatus.failed:
        return AppPyenvInstallStatus.failed;
    }
  }
}
