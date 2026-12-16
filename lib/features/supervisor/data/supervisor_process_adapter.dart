import 'dart:io';

import '../../../core/services/process_environment.dart';
import '../../../core/services/process_tree_kill.dart';
import '../domain/supervisor_process.dart';
import '../domain/supervisor_program.dart';

typedef SupervisorLaunch = Future<SupervisedProcess> Function(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
  Map<String, String>? environment,
});

final class SupervisorProcessAdapter {
  final bool Function() _isWindows;
  final Map<String, String> Function(Map<String, String>) _environment;
  final SupervisorLaunch _launch;

  const SupervisorProcessAdapter({
    this._isWindows = _platformIsWindows,
    this._environment = _enrich,
    this._launch = _launchProcess,
  });

  bool directoryExists(String path) => Directory(path).existsSync();

  Future<void> stop(int pid) => killProcessTree(pid);

  void killSync(int pid) => killProcessTreeSync(pid);

  Future<SupervisedProcess> spawn(SupervisorProgram program) async {
    final workDir = program.workingDir.isEmpty ? null : program.workingDir;
    Future<SupervisedProcess> launch(String executable, List<String> args) =>
        _launch(
          executable,
          args,
          workingDirectory: workDir,
          environment: _environment(program.envVars()),
        );
    if (_isWindows()) return launch('cmd.exe', ['/c', program.command]);
    try {
      return await launch('setsid', ['/bin/sh', '-c', program.command]);
    } catch (_) {
      return launch('/bin/sh', ['-c', program.command]);
    }
  }
}

bool _platformIsWindows() => Platform.isWindows;

Map<String, String> _enrich(Map<String, String> extra) =>
    buildEnrichedEnvironment(extra: extra);

Future<SupervisedProcess> _launchProcess(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
  Map<String, String>? environment,
}) async => _RealSupervisedProcess(
  await Process.start(
    executable,
    arguments,
    workingDirectory: workingDirectory,
    environment: environment,
  ),
);

final class _RealSupervisedProcess implements SupervisedProcess {
  final Process _process;
  _RealSupervisedProcess(this._process);

  @override
  int get pid => _process.pid;
  @override
  Stream<List<int>> get stdout => _process.stdout;
  @override
  Stream<List<int>> get stderr => _process.stderr;
  @override
  Future<int> get exitCode => _process.exitCode;
}
