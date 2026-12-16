import '../domain/pyenv.dart';

/// Orders the optional build-library gate before a pyenv install.
///
/// Presentation supplies the permission prompt and the progress sink; this
/// workflow owns the decision/install ordering and the two distinct "stop"
/// outcomes:
///
/// * the gate returns `false` — the packages were installed (or attempted) and
///   are still missing, so the build cannot work: report failure;
/// * the dialog was disposed while the gate was asking — the user neither
///   allowed nor declined, so nothing was installed, no decline is recorded,
///   and the install is abandoned silently.
///
/// A user who declines is handled inside the gate: it records the decline and
/// returns `true`, exactly like the legacy flow, so the install still runs.
class AppPyenvWorkflow {
  const AppPyenvWorkflow({required this.gate, required this.pyenv});

  final AppPyenvBuildGate gate;
  final AppPyenv pyenv;

  /// Runs the gate and then installs [version] when allowed.
  ///
  /// Returns `true` when the install ran, `false` when the gate rejected it and
  /// null when the dialog was gone before the decision was made.
  Future<bool?> installVersion(
    String version, {
    required Future<bool> Function(AppPyenvInstallPrompt prompt) askPermission,
    void Function(AppPyenvInstallProgress progress)? onProgress,
  }) async {
    final bool depsOk;
    try {
      depsOk = await gate.ensure(
        askPermission: askPermission,
        onProgress: onProgress,
      );
    } on PyenvPromptAbandoned {
      return null;
    }
    if (!depsOk) return false;
    await pyenv.installVersion(version);
    return true;
  }
}
