import 'dart:async';

import 'package:dev_stack/features/databases/domain/database_record.dart';
import 'package:dev_stack/features/databases/domain/database_records.dart';
import 'package:dev_stack/features/databases/presentation/providers/databases_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _PendingRecords extends Fake implements DatabaseRecords {
  final pending = Completer<List<DatabaseRecord>>();
  @override
  Future<List<DatabaseRecord>> list(String engineId) async {
    if (engineId == 'mysql') return pending.future;
    return [DatabaseRecord()..engineAppId = engineId];
  }
}

void main() {
  test('late metadata cannot replace the selected engine records', () async {
    final records = _PendingRecords();
    final container = ProviderContainer.test(
      overrides: [databaseRecordsProvider.overrideWithValue(records)],
    );
    container.listen(databasesProvider, (_, _) {});
    final controller = container.read(databasesProvider.notifier);
    final first = controller.fetchByEngine('mysql');
    await controller.fetchByEngine('postgresql');
    records.pending.complete([DatabaseRecord()..engineAppId = 'mysql']);
    await first;
    expect(
      container.read(databasesProvider).requireValue.single.engineAppId,
      'postgresql',
    );
  });
}
