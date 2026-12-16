import 'dart:async';

import 'package:dev_stack/features/cron/application/cron_scheduler.dart';
import 'package:dev_stack/features/cron/domain/cron_job.dart';
import 'package:dev_stack/features/cron/domain/cron_job_store.dart';
import 'package:dev_stack/features/cron/domain/cron_run.dart';
import 'package:flutter_test/flutter_test.dart';

/// Minimal in-memory store; the dispose test only needs a job to be due.
class _FakeCronJobStore implements CronJobStore {
  _FakeCronJobStore(this.jobs);

  List<CronJob> jobs;

  @override
  List<CronJob> list() => jobs;

  @override
  Stream<List<CronJob>> watch() => Stream.value(jobs);

  @override
  CronJob save(CronJob job) => job;

  @override
  void delete(int id) {
    jobs = jobs.where((job) => job.id != id).toList();
  }

  @override
  bool updateRunSummary(
    int id, {
    required DateTime at,
    required String status,
    int? exitCode,
  }) => jobs.any((job) => job.id == id);
}

void main() {
  test(
    'disposing while a run is in flight does not crash the scheduler',
    () async {
      final gate = Completer<void>();
      final job = CronJob(
        id: 1,
        name: 'job1',
        schedule: '* * * * *',
        command: 'echo hi',
        enabled: true,
      );

      final errors = <Object>[];
      var now = DateTime(2026, 10, 12, 8, 30);
      late CronScheduler scheduler;
      await runZonedGuarded(() async {
        scheduler = CronScheduler(
          store: _FakeCronJobStore([job]),
          clock: () => now,
          runner: (_) async {
            await gate.future;
            return const CronRunResult(exitCode: 0, output: 'ok');
          },
        );

        await scheduler.tick();
        // Advance a minute so the seeded next run becomes due and starts.
        now = DateTime(2026, 10, 12, 8, 31);
        scheduler.tick();
        await Future<void>.delayed(Duration.zero);
      }, (error, stack) => errors.add(error));

      // Dispose while the runner is still blocked: the history entry the run
      // writes its result into is wiped underneath it.
      scheduler.dispose();
      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(
        errors,
        isEmpty,
        reason: 'the in-flight run must not throw after dispose',
      );
    },
  );
}
