import 'supervisor_program.dart';

abstract interface class SupervisedProcess {
  int get pid;
  Stream<List<int>> get stdout;
  Stream<List<int>> get stderr;
  Future<int> get exitCode;
}

typedef SupervisorSpawner = Future<SupervisedProcess> Function(
  SupervisorProgram program,
);

typedef SupervisorTreeKiller = Future<void> Function(int pid);
typedef SupervisorTreeKillerSync = void Function(int pid);

abstract interface class SupervisorLogSink {
  void writeLine(DateTime at, String line);
  Future<void> close();
}

typedef SupervisorLogOpener = SupervisorLogSink Function(SupervisorProgram);
