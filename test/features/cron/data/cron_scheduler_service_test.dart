import 'dart:async';

import 'package:dev_stack/features/cron/application/cron_scheduler.dart';
import 'package:dev_stack/features/cron/domain/cron_job.dart';
import 'package:dev_stack/features/cron/domain/cron_job_store.dart';
import 'package:dev_stack/features/cron/domain/cron_run.dart';
import 'package:flutter_test/flutter_test.dart';

/// In-memory port double: [list] is synchronous and [updateRunSummary] writes
/// only the run-summary fields, returning false when the row is gone.
class _FakeCronJobStore implements CronJobStore {
  _FakeCronJobStore(this.jobs);

  List<CronJob> jobs;
  final List<String> scopes = [];

  @override
  List<CronJob> list() => jobs;

  @override
  Stream<List<CronJob>> watch() => Stream.value(jobs);

  @override
  CronJob save(CronJob job) {
    scopes.add('save');
    if (job.id == 0) {
      job.id = jobs.length + 1;
      jobs = [...jobs, job];
    }
    return job;
  }

  @override
  void delete(int id) {
    scopes.add('delete');
    jobs = jobs.where((job) => job.id != id).toList();
  }

  @override
  bool updateRunSummary(
    int id, {
    required DateTime at,
    required String status,
    int? exitCode,
  }) {
    scopes.add('summary');
    final matches = jobs.where((job) => job.id == id);
    if (matches.isEmpty) return false;
    final job = matches.first;
    job
      ..lastRunAt = at
      ..lastStatus = status
      ..lastExitCode = exitCode;
    return true;
  }
}

void main() {
  late DateTime now;
  late _FakeCronJobStore store;
  late List<String> ranCommands;
  late Completer<void>? gate;
  late CronScheduler scheduler;

  CronJob job({
    int id = 1,
    String schedule = '* * * * *',
    bool enabled = true,
    String command = 'echo hi',
  }) => CronJob(
    id: id,
    name: 'job$id',
    schedule: schedule,
    command: command,
    enabled: enabled,
  );

  CronRunner runner() => (j) async {
    ranCommands.add(j.command);
    if (gate != null) await gate!.future;
    return const CronRunResult(exitCode: 0, output: 'ok');
  };

  CronScheduler build({CronRunner? customRunner}) => CronScheduler(
    store: store,
    clock: () => now,
    runner: customRunner ?? runner(),
  );

  setUp(() {
    now = DateTime(2026, 10, 12, 8, 30);
    store = _FakeCronJobStore([job()]);
    ranCommands = [];
    gate = null;
    scheduler = build();
  });

  tearDown(() => scheduler.dispose());

  test('a due job fires once and advances its next run', () async {
    // First tick seeds the next run; nothing fires yet.
    await scheduler.tick();
    expect(ranCommands, isEmpty);

    // Advance one minute so the seeded next-run is due.
    now = DateTime(2026, 10, 12, 8, 31);
    await scheduler.tick();
    // tick() fires the run without awaiting it, so drain its microtasks first.
    await Future<void>.delayed(Duration.zero);
    expect(ranCommands, ['echo hi']);

    // A second tick at the same instant must not re-fire.
    await scheduler.tick();
    expect(ranCommands.length, 1);
  });

  test('a not-due job does not fire', () async {
    await scheduler.tick();
    now = DateTime(2026, 10, 12, 8, 30, 45); // still inside the same minute
    await scheduler.tick();
    expect(ranCommands, isEmpty);
  });

  test('a disabled job is skipped', () async {
    store.jobs = [job(enabled: false)];
    await scheduler.tick();
    now = DateTime(2026, 10, 12, 9, 0);
    await scheduler.tick();
    expect(ranCommands, isEmpty);
  });

  test('an invalid schedule is skipped', () async {
    store.jobs = [job(schedule: 'nonsense')];
    now = DateTime(2026, 10, 12, 9, 0);
    await scheduler.tick();
    expect(ranCommands, isEmpty);
  });

  test('a run persists its status and exit code', () async {
    await scheduler.tick();
    now = DateTime(2026, 10, 12, 8, 31);
    await scheduler.tick();
    await Future<void>.delayed(Duration.zero);

    expect(store.scopes, contains('summary'));
    expect(store.jobs.single.lastStatus, 'success');
    expect(store.jobs.single.lastExitCode, 0);
    expect(store.jobs.single.lastRunAt, DateTime(2026, 10, 12, 8, 31));
  });

  test('a failing command is recorded as failed', () async {
    scheduler.dispose();
    scheduler = build(
      customRunner: (_) async =>
          const CronRunResult(exitCode: 2, output: 'boom'),
    );
    await scheduler.tick();
    now = DateTime(2026, 10, 12, 8, 31);
    await scheduler.tick();
    await Future<void>.delayed(Duration.zero);

    expect(store.jobs.single.lastStatus, 'failed');
    expect(store.jobs.single.lastExitCode, 2);
  });

  test('a runner exception maps to exit code -1 and a failed status', () async {
    scheduler.dispose();
    scheduler = build(customRunner: (_) async => throw StateError('no shell'));
    await scheduler.runNow(store.jobs.single);

    final record = scheduler.historyFor(1).first;
    expect(record.exitCode, -1);
    expect(record.output, contains('Failed to run'));
    expect(store.jobs.single.lastStatus, 'failed');
    expect(store.jobs.single.lastExitCode, -1);
  });

  test('an in-flight run is never overlapped', () async {
    gate = Completer<void>();
    await scheduler.tick();
    now = DateTime(2026, 10, 12, 8, 31);
    await scheduler.tick(); // starts, blocks on the gate
    expect(scheduler.isRunning(1), isTrue);

    now = DateTime(2026, 10, 12, 8, 32);
    await scheduler.tick(); // must skip: still running
    expect(ranCommands.length, 1);

    gate!.complete();
    await Future<void>.delayed(Duration.zero);
    expect(scheduler.isRunning(1), isFalse);
  });

  test('blocks overlap without queuing missed occurrences', () async {
    gate = Completer<void>();
    await scheduler.tick(); // seed next run at 08:31

    now = DateTime(2026, 10, 12, 8, 31);
    await scheduler.tick(); // fires, blocks on the gate
    await Future<void>.delayed(Duration.zero);
    expect(ranCommands.length, 1);
    expect(scheduler.isRunning(1), isTrue);

    // Two minutes pass while the run is stuck; the missed 08:32/08:33
    // occurrences must not be queued.
    now = DateTime(2026, 10, 12, 8, 33);
    await scheduler.tick();

    gate!.complete();
    gate = null;
    await Future<void>.delayed(Duration.zero);
    expect(scheduler.isRunning(1), isFalse);
    expect(ranCommands.length, 1);

    // Still 08:33: the skipped occurrence must not fire after release either.
    await scheduler.tick();
    await Future<void>.delayed(Duration.zero);
    expect(ranCommands.length, 1);

    // The next real occurrence at 08:34 does fire.
    now = DateTime(2026, 10, 12, 8, 34);
    await scheduler.tick();
    await Future<void>.delayed(Duration.zero);
    expect(ranCommands.length, 2);
  });

  test('a blocked job does not stall other due jobs', () async {
    gate = Completer<void>();
    store.jobs = [
      job(id: 1, command: 'echo one'),
      job(id: 2, command: 'echo two'),
    ];
    // Only job 1 blocks; job 2 must complete within the same pass.
    scheduler.dispose();
    scheduler = build(
      customRunner: (j) async {
        ranCommands.add(j.command);
        if (j.id == 1) await gate!.future;
        return const CronRunResult(exitCode: 0, output: 'ok');
      },
    );
    await scheduler.tick(); // seed both next runs at 08:31

    now = DateTime(2026, 10, 12, 8, 31);
    await scheduler.tick();
    await Future<void>.delayed(Duration.zero);

    expect(ranCommands, containsAll(['echo one', 'echo two']));
    expect(scheduler.isRunning(1), isTrue);
    expect(scheduler.isRunning(2), isFalse, reason: 'second job must finish');

    gate!.complete();
    gate = null;
    await Future<void>.delayed(Duration.zero);
    expect(scheduler.isRunning(1), isFalse);
  });

  test('runNow ignores the schedule', () async {
    await scheduler.runNow(store.jobs.first);
    expect(ranCommands, ['echo hi']);
  });

  test('history is capped at 20 records, newest first', () async {
    // Advance the injected clock between runs: a fixed clock would give every
    // record the same startedAt, so "newest first" could not be observed.
    for (var i = 0; i < 25; i++) {
      now = DateTime(2026, 10, 12, 8, 30).add(Duration(minutes: i));
      await scheduler.runNow(store.jobs.first);
    }
    final history = scheduler.historyFor(1);
    expect(history.length, 20);
    expect(history.first.startedAt.isAfter(history.last.startedAt), isTrue);
  });

  test('statusStream emits the job id on run start', () async {
    final seen = <int>[];
    final sub = scheduler.statusStream.listen(seen.add);
    await scheduler.runNow(store.jobs.first);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await sub.cancel();
    expect(seen, contains(1));
  });

  group('schedule edits (I3)', () {
    test('a changed schedule takes effect on the next tick', () async {
      store.jobs = [job(schedule: '@daily')];
      await scheduler.tick(); // seed @daily (next run is tomorrow)
      expect(ranCommands, isEmpty);

      // The user edits the schedule to "every minute"; the following tick must
      // re-seed from the new expression instead of keeping tomorrow's run.
      store.jobs = [job(schedule: '* * * * *')];
      await scheduler.tick();
      expect(ranCommands, isEmpty); // now 08:30; next run is 08:31

      now = DateTime(2026, 10, 12, 8, 31);
      await scheduler.tick();
      await Future<void>.delayed(Duration.zero);

      expect(ranCommands, ['echo hi']);
    });

    test('an unsatisfiable schedule can recover once edited', () async {
      // Feb 30 can never match; before the fix its `null` next-run was cached
      // permanently and editing it did nothing.
      store.jobs = [job(schedule: '0 0 30 2 *')];
      now = DateTime(2026, 10, 12, 9, 0);
      await scheduler.tick();
      expect(ranCommands, isEmpty);

      store.jobs = [job(schedule: '* * * * *')];
      await scheduler.tick(); // re-seed from the new expression
      expect(ranCommands, isEmpty);

      now = DateTime(2026, 10, 12, 9, 1);
      await scheduler.tick();
      await Future<void>.delayed(Duration.zero);

      expect(ranCommands, ['echo hi']);
    });
  });
}
