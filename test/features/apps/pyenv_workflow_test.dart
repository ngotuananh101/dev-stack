import 'package:dev_stack/app/providers/apps_bindings.dart';
import 'package:dev_stack/features/apps/application/pyenv_workflow.dart';
import 'package:dev_stack/features/apps/presentation/providers/apps_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:dev_stack/features/apps/domain/pyenv.dart';
import 'package:flutter_test/flutter_test.dart';

/// Records what the workflow asked of the gate and whether Python installed.
///
/// Models the core gate's real semantics: declining the optional libraries
/// records the decline and returns `true`, so the build proceeds; only a failed
/// dependency install returns `false`.
final class _RecordingGate implements AppPyenvBuildGate {
  _RecordingGate(this.outcome);

  /// What the core gate would return: true proceeds, false aborts.
  final bool outcome;
  bool ensureCalled = false;
  bool askCalled = false;
  int progressCalls = 0;

  @override
  Future<bool> ensure({
    required Future<bool> Function(AppPyenvInstallPrompt prompt) askPermission,
    void Function(AppPyenvInstallProgress progress)? onProgress,
  }) async {
    ensureCalled = true;
    askCalled = true;
    onProgress?.call(
      const AppPyenvInstallProgress(
        status: AppPyenvInstallStatus.starting,
        message: 'Installing build libraries...',
      ),
    );
    // Mirrors the core gate: a real decline records the key and still returns
    // `true`, so the Python build runs; a failed dependency install returns
    // `false` and aborts it.
    await askPermission(
      const AppPyenvInstallPrompt(
        title: 'Install Python build libraries?',
        message: 'Python needs make to build.',
        command: 'pkexec apt-get install -y make',
      ),
    );
    return outcome;
  }
}

/// A gate that abandons before ever asking, like a disposed dialog.
final class _AbandoningGate implements AppPyenvBuildGate {
  bool ensureCalled = false;

  @override
  Future<bool> ensure({
    required Future<bool> Function(AppPyenvInstallPrompt prompt) askPermission,
    void Function(AppPyenvInstallProgress progress)? onProgress,
  }) async {
    ensureCalled = true;
    throw const PyenvPromptAbandoned();
  }
}

final class _RecordingPyenv implements AppPyenv {
  _RecordingPyenv();

  final List<String> installs = [];
  final List<String> uninstalls = [];
  final List<String> globals = [];
  int stateReads = 0;

  @override
  Future<AppPyenvState> readState() async {
    stateReads++;
    return AppPyenvState(
      installedVersions: [
        '3.11.9',
        '3.12.4',
      ].where((v) => !uninstalls.contains(v)).toList(),
      activeVersion: globals.lastOrNull ?? '3.11.9',
    );
  }

  @override
  Future<List<String>> getInstallableVersions() async => const ['3.13.1'];

  @override
  Future<void> installVersion(String version) async => installs.add(version);

  @override
  Future<void> uninstallVersion(String version) async =>
      uninstalls.add(version);

  @override
  Future<void> globalVersion(String version) async => globals.add(version);
}

void main() {
  // Real semantics: the gate records the decline itself and returns `true`, so
  // the build still runs; this is the parity the brief calls out.
  test(
    'declining the optional libraries records nothing here, and the build runs',
    () async {
      final pyenv = _RecordingPyenv();
      final gate = _RecordingGate(true);
      final workflow = AppPyenvWorkflow(gate: gate, pyenv: pyenv);

      final outcome = await workflow.installVersion(
        '3.13.1',
        askPermission: (_) async => false,
      );

      expect(gate.ensureCalled, isTrue);
      expect(gate.askCalled, isTrue);
      expect(outcome, isTrue);
      expect(pyenv.installs, ['3.13.1']);
    },
  );

  test('a passing gate proceeds and the install runs once', () async {
    final pyenv = _RecordingPyenv();
    final workflow = AppPyenvWorkflow(gate: _RecordingGate(true), pyenv: pyenv);

    final outcome = await workflow.installVersion(
      '3.13.1',
      askPermission: (_) async => true,
    );

    expect(outcome, isTrue);
    expect(pyenv.installs, ['3.13.1']);
  });

  test('an abandoned prompt returns null and never installs', () async {
    final pyenv = _RecordingPyenv();
    final gate = _AbandoningGate();
    final workflow = AppPyenvWorkflow(gate: gate, pyenv: pyenv);

    var asked = false;
    final outcome = await workflow.installVersion(
      '3.13.1',
      askPermission: (_) async {
        asked = true;
        return true;
      },
    );

    expect(gate.ensureCalled, isTrue);
    expect(asked, isFalse);
    expect(outcome, isNull);
    expect(pyenv.installs, isEmpty);
  });

  test(
    'a failed build-dependency gate returns false before installing',
    () async {
      final pyenv = _RecordingPyenv();
      final workflow = AppPyenvWorkflow(
        gate: _RecordingGate(false),
        pyenv: pyenv,
      );

      final outcome = await workflow.installVersion(
        '3.13.1',
        askPermission: (_) async => true,
      );

      expect(outcome, isFalse);
      expect(pyenv.installs, isEmpty);
    },
  );

  test('progress reaches the caller with the typed status', () async {
    final seen = <AppPyenvInstallStatus>[];
    final workflow = AppPyenvWorkflow(
      gate: _RecordingGate(true),
      pyenv: _RecordingPyenv(),
    );

    await workflow.installVersion(
      '3.13.1',
      askPermission: (_) async => true,
      onProgress: (progress) => seen.add(progress.status),
    );

    expect(seen, [AppPyenvInstallStatus.starting]);
  });

  test(
    'global and uninstall refresh the watched pyenv state once each',
    () async {
      final pyenv = _RecordingPyenv();
      final container = ProviderContainer.test(
        overrides: appsOverrides(pyenv: pyenv),
      );
      container.listen(appPyenvStateProvider, (_, _) {});
      final controller = container.read(appCatalogControllerProvider);
      Future<AppPyenvState> current() =>
          container.read(appPyenvStateProvider.future);
      expect((await current()).activeVersion, '3.11.9');
      await controller.setGlobalPyenvVersion('3.12.4');
      expect((await current()).activeVersion, '3.12.4');
      await controller.uninstallPyenvVersion('3.11.9');
      expect((await current()).installedVersions, ['3.12.4']);
      expect(pyenv.stateReads, 3);
      expect(pyenv.uninstalls, ['3.11.9']);
      expect(pyenv.globals, ['3.12.4']);
    },
  );
}
