import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../apps/domain/app_model.dart';
import '../../domain/database_record.dart';
import '../../domain/database_records.dart';
import '../../application/database_workflow.dart';

final databaseRecordsProvider = Provider<DatabaseRecords>(
  (ref) =>
      throw StateError('Bind databaseRecordsProvider via databasesOverrides'),
);

final databaseWorkflowProvider = Provider<DatabaseWorkflow>(
  (ref) =>
      throw StateError('Bind databaseWorkflowProvider via databasesOverrides'),
);
final databasesProvider =
    AsyncNotifierProvider.autoDispose<Databases, List<DatabaseRecord>>(
      Databases.new,
    );

class Databases extends AsyncNotifier<List<DatabaseRecord>> {
  int _generation = 0;
  String? _selectedEngine;
  DatabaseWorkflow get _workflow => ref.read(databaseWorkflowProvider);
  @override
  FutureOr<List<DatabaseRecord>> build() {
    return [];
  }

  Future<void> fetchByEngine(String engineAppId) async {
    final generation = ++_generation;
    _selectedEngine = engineAppId;
    state = const AsyncValue.loading();
    final result = await AsyncValue.guard(
      () => ref.read(databaseRecordsProvider).list(engineAppId),
    );
    if (ref.mounted && generation == _generation) state = result;
  }

  Future<void> _refresh(String engineId) async {
    if (!ref.mounted ||
        (_selectedEngine != null && _selectedEngine != engineId)) {
      return;
    }
    await fetchByEngine(engineId);
  }

  Future<void> syncDatabases(AppModel app) async {
    await _workflow.syncDatabases(app);
    await _refresh(app.appId);
  }

  Future<void> addDatabase({
    required AppModel app,
    required String name,
    required String user,
    required String password,
    String? note,
  }) async {
    await _workflow.addDatabase(
      app: app,
      name: name,
      user: user,
      password: password,
      note: note,
    );
    await _refresh(app.appId);
  }

  Future<void> updateDatabase({
    required AppModel app,
    required DatabaseRecord record,
    required String newUser,
    required String newPassword,
    String? newNote,
  }) async {
    await _workflow.updateDatabase(
      app: app,
      record: record,
      newUser: newUser,
      newPassword: newPassword,
      newNote: newNote,
    );
    await _refresh(app.appId);
  }

  Future<void> deleteDatabase(AppModel app, DatabaseRecord record) async {
    await _workflow.deleteDatabase(app, record);
    await _refresh(app.appId);
  }
}
