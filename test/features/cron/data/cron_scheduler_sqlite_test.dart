import 'dart:async';

import 'package:dev_stack/features/cron/application/cron_scheduler.dart';
import 'package:dev_stack/features/cron/domain/cron_job.dart';
import 'package:dev_stack/features/cron/domain/cron_run.dart';
import 'package:dev_stack/features/cron/domain/cron_job_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/features/cron/data/sqlite_cron_store.dart';

void main() {
  group('CronScheduler SQLite persistence', () {
    late AppDatabase db;
    late CronScheduler scheduler;
    var now = DateTime(2026, 10, 12, 8, 30);

    setUp(() {
      db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
      now = DateTime(2026, 10, 12, 8, 30);
    });

    tearDown(() {
      scheduler.dispose();
      db.close();
    });

    CronJob seedJob({
      String name = 'job1',
      String schedule = '* * * * *',
      String command = 'echo hi',
      String workingDir = '/tmp/work',
      bool enabled = true,
    }) {
      final job = CronJob(
        name: name,
        schedule: schedule,
        command: command,
        workingDir: workingDir,
        enabled: enabled,
      );
      return SqliteCronStore(db).save(job);
    }

    Future<void> startDueRun({
      required Completer<void> gate,
      CronRunResult result = const CronRunResult(exitCode: 0, output: 'ok'),
    }) async {
      final CronJobStore store = SqliteCronStore(db);
      scheduler = CronScheduler(
        store: store,
        clock: () => now,
        runner: (_) async {
          await gate.future;
          return result;
        },
      );
      await scheduler.tick(); // seed next run
      now = DateTime(2026, 10, 12, 8, 31);
      await scheduler.tick(); // fire
      await Future<void>.delayed(Duration.zero);
      expect(scheduler.isRunning(1), isTrue);
    }

    test('preserves edits made while a run is in flight', () async {
      seedJob();
      final gate = Completer<void>();
      await startDueRun(gate: gate);

      // Edit non-run fields while the run is in progress.
      final edited = SqliteCronStore(db).get(1)!;
      edited
        ..name = 'edited-name'
        ..schedule = '*/5 * * * *'
        ..command = 'echo edited'
        ..workingDir = '/tmp/edited'
        ..enabled = false;
      SqliteCronStore(db).save(edited);

      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final stored = SqliteCronStore(db).get(1);
      expect(stored, isNotNull);
      expect(stored!.name, 'edited-name');
      expect(stored.schedule, '*/5 * * * *');
      expect(stored.command, 'echo edited');
      expect(stored.workingDir, '/tmp/edited');
      expect(stored.enabled, isFalse);
      expect(stored.lastStatus, 'success');
      expect(stored.lastExitCode, 0);
      expect(stored.lastRunAt, DateTime(2026, 10, 12, 8, 31));
    });

    test('does not resurrect a job deleted between start and finish', () async {
      seedJob();
      final gate = Completer<void>();
      await startDueRun(gate: gate);

      SqliteCronStore(db).delete(1);
      expect(SqliteCronStore(db).get(1), isNull);

      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(
        SqliteCronStore(db).get(1),
        isNull,
        reason: 'completing a deleted job must not reinsert a stale snapshot',
      );
    });

    test('retires history when deletion is observed at completion', () async {
      seedJob();
      final gate = Completer<void>();
      await startDueRun(gate: gate);
      expect(scheduler.historyFor(1), isNotEmpty);

      // Delete without running another tick so cleanup is observed only when
      // the in-flight run persists its result.
      SqliteCronStore(db).delete(1);

      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(
        scheduler.historyFor(1),
        isEmpty,
        reason: 'deleted job history must not be retained or repopulated',
      );
    });

    test(
      'does not resurrect or keep history when deleted before start persists',
      () async {
        seedJob();
        final gate = Completer<void>();
        final started = Completer<void>();
        final CronJobStore store = SqliteCronStore(db);
        scheduler = CronScheduler(
          store: store,
          clock: () => now,
          runner: (_) async {
            started.complete();
            await gate.future;
            return const CronRunResult(exitCode: 0, output: 'ok');
          },
        );
        await scheduler.tick();
        now = DateTime(2026, 10, 12, 8, 31);

        // Remove the job after it is loaded as due but before the run persists
        // its "running" state.
        SqliteCronStore(db).delete(1);
        await scheduler.tick();
        await Future<void>.delayed(Duration.zero);

        expect(scheduler.isRunning(1), isFalse);
        expect(started.isCompleted, isFalse);
        expect(SqliteCronStore(db).get(1), isNull);
        expect(scheduler.historyFor(1), isEmpty);

        // Unblock in case of regression where runner started; should be no-op.
        if (!gate.isCompleted) gate.complete();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(SqliteCronStore(db).get(1), isNull);
        expect(scheduler.historyFor(1), isEmpty);
      },
    );

    test('tick retires history for deleted jobs', () async {
      seedJob();
      final CronJobStore store = SqliteCronStore(db);
      scheduler = CronScheduler(
        store: store,
        clock: () => now,
        runner: (_) async => const CronRunResult(exitCode: 0, output: 'ok'),
      );

      await scheduler.runNow(SqliteCronStore(db).get(1)!);
      expect(scheduler.historyFor(1), hasLength(1));

      SqliteCronStore(db).delete(1);
      await scheduler.tick();

      expect(scheduler.historyFor(1), isEmpty);
    });
  });
}
