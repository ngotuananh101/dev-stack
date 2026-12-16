import 'supervisor_program.dart';

abstract interface class SupervisorProgramStore {
  List<SupervisorProgram> list();
  Stream<List<SupervisorProgram>> watch();
  List<SupervisorProgram> listAutoStartEnabled();
  SupervisorProgram? get(int id);
  SupervisorProgram save(SupervisorProgram program);
  void delete(int id);
}
