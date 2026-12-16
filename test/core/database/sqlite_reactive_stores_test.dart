import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/features/cron/data/sqlite_cron_store.dart';
import 'package:dev_stack/features/cron/domain/cron_job.dart';
import 'package:dev_stack/features/supervisor/data/sqlite_supervisor_store.dart';
import 'package:dev_stack/features/supervisor/domain/supervisor_program.dart';
import 'package:dev_stack/features/tunnels/data/sqlite_tunnels_store.dart';
import 'package:dev_stack/features/tunnels/domain/tunnel_model.dart';
import 'package:dev_stack/features/tunnels/domain/tunnel_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase.openInMemory(defaultBaseDir: '/default'));
  tearDown(() => db.close());

  Future<void> verifyWatch<T>({
    required Stream<List<T>> snapshots,
    required T Function() save,
    required int Function(T) id,
    required void Function(int) delete,
  }) async {
    final events = <List<int>>[];
    final subscription = snapshots.listen(
      (rows) => events.add(rows.map(id).toList()),
    );
    // Writes before the initial snapshot is delivered must not be missed.
    final row = save();
    delete(id(row));
    await pumpEventQueue();
    expect(events, [
      <int>[],
      [id(row)],
      <int>[],
    ]);
    await subscription.cancel();
    save();
    await pumpEventQueue();
    expect(events, hasLength(3));
  }

  test(
    'tunnel watches receive every committed snapshot across stores',
    () async {
      final store = SqliteTunnelsStore(db);
      final writer = SqliteTunnelsStore(db);
      await verifyWatch(
        snapshots: store.watch(),
        save: () => writer.save(_tunnel()),
        id: (row) => row.id,
        delete: writer.delete,
      );
      final row = store.listAutoStart().single;
      expect(row.authToken, 'fixture-token');
      expect(row.customDomain, 'example.test');
      expect(row.targetSiteDomain, 'café.test');
      expect(row.lastActiveAt, DateTime(2026));
    },
  );

  test('tunnel store port assigns IDs and filters auto-start rows', () async {
    final TunnelStore store = SqliteTunnelsStore(db);
    final first = TunnelModel(name: 'First', autoStart: true);
    final second = TunnelModel(name: 'Second', autoStart: false);

    final savedFirst = store.save(first);
    final savedSecond = store.save(second);

    expect(savedFirst.id, isNot(0));
    expect(savedSecond.id, isNot(savedFirst.id));
    expect(store.listAutoStart().map((row) => row.id), [savedFirst.id]);

    store.delete(savedFirst.id);
    expect(store.listAutoStart(), isEmpty);
    expect(SqliteTunnelsStore(db).get(savedFirst.id), isNull);
  });

  test('cron watches receive changes but not failed or no-op writes', () async {
    final store = SqliteCronStore(db);
    final writer = SqliteCronStore(db);
    await verifyWatch(
      snapshots: store.watch(),
      save: () => writer.save(_job('backup')),
      id: (row) => row.id,
      delete: writer.delete,
    );
    final events = <List<CronJob>>[];
    final subscription = store.watch().listen(events.add);
    expect(
      () => writer.save(_job('backup')),
      throwsA(isA<DatabaseQueryException>()),
    );
    writer.delete(-1);
    await pumpEventQueue();
    expect(events, hasLength(1));
    expect(events.single.single.name, 'backup');
    await subscription.cancel();
  });

  test(
    'a delayed cron result preserves edits and never revives a deleted job',
    () {
      final store = SqliteCronStore(db);
      final job = store.save(_job('backup'));
      store.save(
        job
          ..command = 'new command'
          ..schedule = '@hourly',
      );
      final at = DateTime(2026, 12, 10, 12, 0, 0, 42, 17);
      expect(
        store.updateRunSummary(job.id, at: at, status: 'failed', exitCode: 7),
        isTrue,
      );
      final updated = store.get(job.id)!;
      expect(updated.command, 'new command');
      expect(updated.schedule, '@hourly');
      expect(updated.lastRunAt, at);
      expect(updated.lastStatus, 'failed');
      expect(updated.lastExitCode, 7);
      store.delete(job.id);
      final replacement = store.save(_job('backup'));
      expect(replacement.id, greaterThan(job.id));
      expect(
        store.updateRunSummary(job.id, at: at, status: 'success'),
        isFalse,
      );
      expect(store.get(replacement.id)!.lastStatus, isNull);
    },
  );

  test(
    'supervisor watches and auto-start filter respect latest policy',
    () async {
      final store = SqliteSupervisorStore(db);
      final writer = SqliteSupervisorStore(db);
      final previous = writer.save(_program('worker'));
      writer.delete(previous.id);
      await verifyWatch(
        snapshots: store.watch(),
        save: () => writer.save(_program('worker')),
        id: (row) => row.id,
        delete: writer.delete,
      );
      final worker = store.listAutoStartEnabled().single;
      expect(worker.id, greaterThan(previous.id));
      expect(worker.environmentJson, '{"LOG":"café"}');
      writer.save(_program('disabled')..enabled = false);
      writer.save(_program('manual')..autoStart = false);
      expect(store.listAutoStartEnabled().map((row) => row.id), [worker.id]);
      writer.delete(worker.id);
      expect(() => writer.save(worker), throwsStateError);
      expect(store.get(worker.id), isNull);
    },
  );

  test('closing the database ends watches', () async {
    final done = expectLater(
      SqliteTunnelsStore(db).watch(),
      emitsInOrder([isEmpty, emitsDone]),
    );
    db.close();
    await done;
  });
}

TunnelModel _tunnel() => TunnelModel(
  name: 'Web',
  provider: 'ngrok',
  targetType: 'site',
  targetSiteDomain: 'café.test',
  authToken: 'fixture-token',
  customDomain: 'example.test',
  autoStart: true,
  lastActiveAt: DateTime(2026),
);

CronJob _job(String name) =>
    CronJob(name: name, command: "printf 'café'", schedule: '@daily');

SupervisorProgram _program(String name) => SupervisorProgram(
  name: name,
  command: 'worker',
  autoStart: true,
  environmentJson: '{"LOG":"café"}',
);
