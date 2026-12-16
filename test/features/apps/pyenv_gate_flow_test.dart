import 'dart:io';

import 'package:dev_stack/core/services/pyenv_build_deps.dart';
import 'package:dev_stack/core/services/pyenv_build_deps_declines.dart';
import 'package:dev_stack/core/services/ssl_preference.dart';
import 'package:dev_stack/features/apps/application/pyenv_workflow.dart';
import 'package:dev_stack/features/apps/data/pyenv_adapter.dart';
import 'package:dev_stack/features/apps/domain/pyenv.dart';
import 'package:flutter_test/flutter_test.dart';

/// Counts every call into the real package gate, so the test can prove a
/// disposed dialog never reaches it.
final class _CountingBuildDeps implements PyenvBuildDeps {
  int calls = 0;

  @override
  Future<bool> ensureBeforeInstall({
    required Future<bool> Function(SslInstallPrompt prompt) askPermission,
    void Function(SslInstallProgress progress)? onProgress,
  }) async {
    calls++;
    return askPermission(
      const SslInstallPrompt(
        title: 'Install Python build libraries?',
        message: 'Python needs make to build.',
        command: 'pkexec dnf install -y make',
      ),
    );
  }
}

// The real gate's `ensureBeforeInstall` reads /etc/os-release, probes headers
// and can run the package manager, so these tests drive its injectable
// `ensureBuildDeps` core with the same inputs it would compute on Linux.
final class _RealGate implements PyenvBuildDeps {
  _RealGate(this.declines);

  final PyenvBuildDepsDeclines declines;
  int runs = 0;
  int elevatedCalls = 0;

  @override
  Future<bool> ensureBeforeInstall({
    required Future<bool> Function(SslInstallPrompt prompt) askPermission,
    void Function(SslInstallProgress progress)? onProgress,
  }) async {
    runs++;
    return PyenvBuildDeps.ensureBuildDeps(
      askPermission: askPermission,
      declines: declines,
      missingPackages: const ['make'],
      package: (packageManager: 'dnf', packageNames: const ['make']),
      pkexecAvailable: () async => true,
      runElevated: (executable, arguments) async {
        elevatedCalls++;
        return ProcessResult(0, 0, '', '');
      },
      onProgress: onProgress,
      missingAfterwards: () async => const [],
    );
  }
}

final class _RecordingPyenv implements AppPyenv {
  final List<String> installs = [];

  @override
  Future<AppPyenvState> readState() async =>
      const AppPyenvState(installedVersions: [], activeVersion: null);

  @override
  Future<List<String>> getInstallableVersions() async => const ['3.13.1'];

  @override
  Future<void> installVersion(String version) async => installs.add(version);

  @override
  Future<void> uninstallVersion(String version) async {}

  @override
  Future<void> globalVersion(String version) async {}
}

void main() {
  late Directory tempDir;
  late PyenvBuildDepsDeclines declines;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('ponta_pyenv_gate_');
    declines = PyenvBuildDepsDeclines('${tempDir.path}/declines.json');
  });

  tearDown(() async {
    if (tempDir.existsSync()) await tempDir.delete(recursive: true);
  });

  test(
    'a disposed dialog abandons before the real gate, so no decline is written',
    () async {
      final counting = _CountingBuildDeps();
      final gate = AppPyenvBuildGateAdapter(
        canAsk: () => false,
        buildDeps: () => counting,
      );
      final pyenv = _RecordingPyenv();
      final workflow = AppPyenvWorkflow(gate: gate, pyenv: pyenv);

      var asked = false;
      final outcome = await workflow.installVersion(
        '3.13.1',
        askPermission: (_) async {
          asked = true;
          return false;
        },
      );

      expect(outcome, isNull);
      expect(asked, isFalse);
      expect(counting.calls, 0);
      expect(await declines.read(), isEmpty);
      expect(pyenv.installs, isEmpty);
    },
  );

  test(
    'a real decline records the key and still proceeds with the build',
    () async {
      final real = _RealGate(declines);
      final gate = AppPyenvBuildGateAdapter(
        canAsk: () => true,
        buildDeps: () => real,
      );
      final pyenv = _RecordingPyenv();
      final workflow = AppPyenvWorkflow(gate: gate, pyenv: pyenv);

      final prompts = <String>[];
      final outcome = await workflow.installVersion(
        '3.13.1',
        askPermission: (prompt) async {
          prompts.add(prompt.command);
          return false;
        },
      );

      expect(prompts.single, contains('dnf install'));
      expect(real.runs, 1);
      expect(real.elevatedCalls, 0);
      expect(await declines.read(), {'make'});
      // The core gate returns true for a decline: the build proceeds.
      expect(outcome, isTrue);
      expect(pyenv.installs, ['3.13.1']);
    },
  );

  test('a failed dependency install returns false and installs no Python', () async {
    final real = _RealGate(declines);
    final pyenv = _RecordingPyenv();

    final failing = _FailingGate(declines);
    final failingGate = AppPyenvBuildGateAdapter(
      canAsk: () => true,
      buildDeps: () => failing,
    );
    final failingWorkflow = AppPyenvWorkflow(gate: failingGate, pyenv: pyenv);

    final outcome = await failingWorkflow.installVersion(
      '3.13.1',
      askPermission: (_) async => true,
    );

    expect(failing.runs, 1);
    expect(outcome, isFalse);
    expect(pyenv.installs, isEmpty);
    expect(await declines.read(), isEmpty);
    // The passing gate is untouched by the failing run.
    expect(real.runs, 0);
  });
}

/// Runs the real gate with a failing elevated install.
final class _FailingGate implements PyenvBuildDeps {
  _FailingGate(this.declines);

  final PyenvBuildDepsDeclines declines;
  int runs = 0;

  @override
  Future<bool> ensureBeforeInstall({
    required Future<bool> Function(SslInstallPrompt prompt) askPermission,
    void Function(SslInstallProgress progress)? onProgress,
  }) async {
    runs++;
    return PyenvBuildDeps.ensureBuildDeps(
      askPermission: askPermission,
      declines: declines,
      missingPackages: const ['make'],
      package: (packageManager: 'dnf', packageNames: const ['make']),
      pkexecAvailable: () async => true,
      runElevated: (executable, arguments) async =>
          ProcessResult(0, 1, '', 'lock'),
      onProgress: onProgress,
      missingAfterwards: () async => const [],
    );
  }
}
