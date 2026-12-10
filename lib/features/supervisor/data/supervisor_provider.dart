import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/database/app_database_provider.dart';
import 'sqlite_supervisor_store.dart';
import '../domain/supervisor_program.dart';
import 'supervisor_manager.dart';

/// Committed configurations, including the initial snapshot.
final supervisorProgramsProvider = StreamProvider<List<SupervisorProgram>>(
  (ref) => SqliteSupervisorStore(ref.watch(appDatabaseProvider)).watch(),
);

/// Live status per program id, following the manager's broadcast stream.
final supervisorStatusProvider =
    NotifierProvider<SupervisorStatusNotifier, Map<int, SupervisorStatus>>(
      SupervisorStatusNotifier.new,
    );

class SupervisorStatusNotifier extends Notifier<Map<int, SupervisorStatus>> {
  late SupervisorManager _manager;
  StreamSubscription<int>? _subscription;

  @override
  Map<int, SupervisorStatus> build() {
    _manager = ref.watch(supervisorManagerProvider);
    _subscription = _manager.statusStream.listen((id) {
      state = {...state, id: _manager.statusOf(id)};
    });
    ref.onDispose(() {
      _subscription?.cancel();
      _subscription = null;
    });
    // Seed from the manager's current statuses so a program already running
    // when the page first opens (e.g. auto-started at launch) is not shown as
    // stopped before its first status event.
    return _manager.statuses;
  }

  SupervisorStatus statusOf(int programId) =>
      state[programId] ?? _manager.statusOf(programId);
}

/// Saves a configuration and exposes the assigned ID to form callers.
class SupervisorProgramsRepository {
  final SqliteSupervisorStore _store;
  SupervisorProgramsRepository(this._store);

  static bool isNew(SupervisorProgram row) => row.id == 0;

  Future<void> save(SupervisorProgram row) async {
    row.id = _store.save(row).id;
  }

  Future<void> delete(int id) async => _store.delete(id);
}

final supervisorRepositoryProvider = Provider<SupervisorProgramsRepository>(
  (ref) => SupervisorProgramsRepository(
    SqliteSupervisorStore(ref.watch(appDatabaseProvider)),
  ),
);
