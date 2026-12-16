import 'package:dev_stack/features/supervisor/application/supervisor_manager.dart';
import 'package:dev_stack/features/supervisor/domain/supervisor_process.dart';
import 'package:dev_stack/features/supervisor/domain/supervisor_program.dart';
import 'package:dev_stack/features/supervisor/domain/supervisor_program_store.dart';

SupervisorManager fixtureSupervisor({
  SupervisorProgramStore? store,
  required SupervisorSpawner spawner,
  SupervisorTreeKiller? treeKiller,
  SupervisorTreeKillerSync? treeKillerSync,
  Future<void> Function(Duration)? delay,
}) => SupervisorManager(
  store: store ?? FixtureSupervisorStore(),
  spawner: spawner,
  treeKiller: treeKiller ?? (_) async {},
  treeKillerSync: treeKillerSync ?? (_) {},
  directoryExists: (_) => true,
  openLog: (_) => FixtureSupervisorSink(),
  now: () => DateTime.utc(2026, 12, 15),
  delay: delay ?? (_) async {},
  reportError: (_) async {},
);

class FixtureSupervisorStore implements SupervisorProgramStore {
  final rows = <int, SupervisorProgram>{};
  @override
  List<SupervisorProgram> list() => rows.values.toList();
  @override
  List<SupervisorProgram> listAutoStartEnabled() =>
      list().where((p) => p.enabled && p.autoStart).toList();
  @override
  Stream<List<SupervisorProgram>> watch() => Stream.value(list());
  @override
  SupervisorProgram? get(int id) => rows[id];
  @override
  SupervisorProgram save(SupervisorProgram program) =>
      rows[program.id] = program;
  @override
  void delete(int id) => rows.remove(id);
}

class FixtureSupervisorSink implements SupervisorLogSink {
  final lines = <(DateTime, String)>[];
  int closes = 0;
  @override
  Future<void> close() async => closes++;
  @override
  void writeLine(DateTime at, String line) => lines.add((at, line));
}
