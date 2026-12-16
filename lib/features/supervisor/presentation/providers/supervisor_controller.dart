import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/supervisor_manager.dart';
import '../../domain/supervisor_program.dart';
import '../../domain/supervisor_program_store.dart';
import '../../domain/supervisor_status.dart';
import 'supervisor_dependencies.dart';

final supervisorProgramsProvider =
    StreamProvider.autoDispose<List<SupervisorProgram>>(
      (ref) => ref.watch(supervisorProgramStoreProvider).watch(),
    );

final supervisorStatusProvider =
    NotifierProvider.autoDispose<
      SupervisorStatusNotifier,
      Map<int, SupervisorStatus>
    >(SupervisorStatusNotifier.new);

class SupervisorStatusNotifier extends Notifier<Map<int, SupervisorStatus>> {
  @override
  Map<int, SupervisorStatus> build() {
    final manager = ref.watch(supervisorManagerProvider);
    final subscription = manager.statusStream.listen((id) {
      state = {...state, id: manager.statusOf(id)};
    });
    ref.onDispose(() => unawaited(subscription.cancel()));
    return manager.statuses;
  }
}

final supervisorControllerProvider = Provider<SupervisorController>((ref) {
  return SupervisorController._(
    ref.watch(supervisorManagerProvider),
    ref.watch(supervisorProgramStoreProvider),
  );
});

final class SupervisorController {
  final SupervisorManager _manager;
  final SupervisorProgramStore _store;
  SupervisorController._(this._manager, this._store);

  Future<bool> start(SupervisorProgram program) => _manager.start(program);
  Future<bool> stop(int id) => _manager.stop(id);
  Future<bool> restart(SupervisorProgram program) => _manager.restart(program);
  int? getPid(int id) => _manager.getPid(id);
  List<String> getLogBuffer(int id) => _manager.getLogBuffer(id);
  Stream<String> getLogStream(int id) => _manager.getLogStream(id);
  void clearLogs(int id) => _manager.clearLogs(id);

  Future<void> save(SupervisorProgram program) async {
    program.id = _store.save(program).id;
  }

  Future<void> delete(int id) => _manager.delete(id);
}
