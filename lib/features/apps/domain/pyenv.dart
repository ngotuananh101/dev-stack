/// Python version management for the Pyenv modal, without a provider or a
/// process.
///
/// The state mirrors what the modal renders; the operations mirror the pyenv
/// commands the modal used to call through the data notifier. Implementations
/// own executable resolution, environment variables and process execution.
class AppPyenvState {
  const AppPyenvState({
    required this.installedVersions,
    required this.activeVersion,
  });

  final List<String> installedVersions;
  final String? activeVersion;
}

/// What the build-dependency gate asks the user.
///
/// A plain-Dart copy of the core prompt so the application layer needs no
/// Flutter, services or SSL import.
class AppPyenvInstallPrompt {
  const AppPyenvInstallPrompt({
    required this.title,
    required this.message,
    required this.command,
  });

  final String title;
  final String message;
  final String command;
}

/// Where the build-dependency gate is.
enum AppPyenvInstallStatus { starting, succeeded, failed }

/// Progress of the optional build-library install, already shaped as an
/// app-level value; the adapter maps the core `InstallStatus` onto it.
class AppPyenvInstallProgress {
  const AppPyenvInstallProgress({
    required this.status,
    required this.message,
  });

  final AppPyenvInstallStatus status;
  final String message;
}

/// Lists and mutates the pyenv-managed Python versions.
abstract interface class AppPyenv {
  /// The installed versions and the active one.
  Future<AppPyenvState> readState();

  /// Versions available to install, newest patch per major.minor.
  Future<List<String>> getInstallableVersions();

  /// Installs [version]. Throws with the legacy pyenv message on failure.
  Future<void> installVersion(String version);

  /// Uninstalls [version].
  Future<void> uninstallVersion(String version);

  /// Sets [version] as the global Python.
  Future<void> globalVersion(String version);
}

/// Makes sure the system libraries a Python build needs are present.
///
/// Returns `true` when the install may proceed. A user who explicitly declines
/// records the decline and still returns `true` (the build proceeds without the
/// packages). Only a gate that runs, installs and still finds the packages
/// missing returns `false`. A disposed dialog is not a decline: implementations
/// signal it with [PyenvPromptAbandoned] and the workflow stops without writing
/// a persistent decline.
abstract interface class AppPyenvBuildGate {
  /// Runs the gate. [askPermission] returns the user's answer, and may throw
  /// [PyenvPromptAbandoned] when the dialog is gone.
  Future<bool> ensure({
    required Future<bool> Function(AppPyenvInstallPrompt prompt) askPermission,
    void Function(AppPyenvInstallProgress progress)? onProgress,
  });
}

/// Raised inside [AppPyenvBuildGate.ensure] when the caller can no longer ask
/// (the dialog was disposed). Never treated as a user decline.
class PyenvPromptAbandoned implements Exception {
  const PyenvPromptAbandoned();
}
