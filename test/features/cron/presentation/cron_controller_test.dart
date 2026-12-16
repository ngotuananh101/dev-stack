import 'dart:async';

import 'package:dev_stack/app/providers/cron_bindings.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/core/database/app_database_provider.dart';
import 'package:dev_stack/features/cron/application/cron_scheduler.dart';
import 'package:dev_stack/features/cron/data/sqlite_cron_store.dart';
import 'package:dev_stack/features/cron/domain/cron_job.dart';
import 'package:dev_stack/features/cron/domain/cron_job_store.dart';
import 'package:dev_stack/features/cron/domain/cron_run.dart';
import 'package:dev_stack/features/cron/presentation/providers/cron_controller.dart';
import 'package:dev_stack/features/cron/presentation/providers/cron_dependencies.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// An in-memory port double whose [save] assigns id 42 to a new job, proving
/// the controller surfaces the store's id rather than the input's `0`.
class _FakeCronJobStore implements CronJobStore {
  final List<CronJob> jobs = [];

  @override
  List<CronJob> list() => List.of(jobs);

  @override
  Stream<List<CronJob>> watch() => Stream.value(list());

  @override
  CronJob save(CronJob job) {
    job.id = 42;
    jobs.add(job);
    return job;
  }

  @override
  void delete(int id) => jobs.removeWhere((job) => job.id == id);

  @override
  bool updateRunSummary(
    int id, {
    required DateTime at,
    required String status,
    int? exitCode,
  }) => jobs.any((job) => job.id == id);
}

CronJob _job({int id = 0, String name = 'nightly', bool enabled = true}) =>
    CronJob(
      id: id,
      name: name,
      schedule: '@daily',
      command: 'echo hi',
      enabled: enabled,
    );

void main() {
  group('CronController.save', () {
    test('returns the id assigned by the injected store, not zero', () async {
      final store = _FakeCronJobStore();
      final scheduler = CronScheduler(
        store: store,
        runner: (_) async => const CronRunResult(exitCode: 0, output: ''),
      );
      addTearDown(scheduler.dispose);
      final controller = CronController(store, scheduler);

      final saved = await controller.save(_job());

      expect(saved.id, 42);
      expect(store.jobs.single.id, 42);
    });
  });

  group('CronController.setEnabled', () {
    test('writes the flag through the store', () async {
      final store = _FakeCronJobStore();
      final scheduler = CronScheduler(
        store: store,
        runner: (_) async => const CronRunResult(exitCode: 0, output: ''),
      );
      addTearDown(scheduler.dispose);
      final controller = CronController(store, scheduler);
      final job = _job(id: 7);

      await controller.setEnabled(job, false);

      expect(job.enabled, isFalse);
      expect(store.jobs.single.enabled, isFalse);
    });
  });

  group('SQLite persistence', () {
    late AppDatabase db;
    late SqliteCronStore store;
    late CronScheduler scheduler;
    late CronController controller;

    setUp(() {
      db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
      store = SqliteCronStore(db);
      scheduler = CronScheduler(
        store: store,
        runner: (_) async => const CronRunResult(exitCode: 0, output: 'ok'),
      );
      controller = CronController(store, scheduler);
    });

    tearDown(() {
      scheduler.dispose();
      db.close();
    });

    test(
      'a stale edit keeps its id, its new name and the newer summary',
      () async {
        final saved = await controller.save(_job(name: 'original'));
        final staleSnapshot = CronJob(
          id: saved.id,
          name: 'original',
          schedule: '@daily',
          command: 'echo hi',
          enabled: true,
          lastStatus: saved.lastStatus,
        );

        // A run finishes after the form opened: only the summary changes.
        final at = DateTime(2026, 12, 11, 9);
        expect(
          store.updateRunSummary(
            saved.id,
            at: at,
            status: 'success',
            exitCode: 0,
          ),
          isTrue,
        );

        final edited = await controller.save(
          CronJob(
            id: staleSnapshot.id,
            name: 'renamed',
            schedule: staleSnapshot.schedule,
            command: staleSnapshot.command,
            enabled: staleSnapshot.enabled,
          ),
        );

        expect(edited.id, saved.id);
        final row = store.get(saved.id)!;
        expect(row.name, 'renamed');
        expect(row.lastStatus, 'success');
        expect(row.lastExitCode, 0);
        expect(row.lastRunAt, at);
      },
    );

    test('saving a deleted row throws and does not reinsert it', () async {
      final saved = await controller.save(_job(name: 'to-delete'));
      await controller.delete(saved.id);
      expect(store.list(), isEmpty);

      await expectLater(
        controller.save(
          CronJob(
            id: saved.id,
            name: 'resurrect',
            schedule: '@daily',
            command: 'echo hi',
          ),
        ),
        throwsA(isA<StateError>()),
      );
      expect(store.list(), isEmpty);
    });
  });

  group('history projection', () {
    late AppDatabase db;
    late ProviderContainer scope;
    late Completer<void> gate;
    late List<String> ran;

    setUp(() async {
      db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
      gate = Completer<void>();
      ran = [];
      scope = ProviderContainer.test(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          ...cronOverrides(
            runner: (job) async {
              ran.add(job.command);
              await gate.future;
              return const CronRunResult(exitCode: 0, output: 'done');
            },
          ),
        ],
      );
      addTearDown(scope.dispose);
      addTearDown(db.close);
    });

    test(
      'subscribing during a run shows the in-flight record, then completion',
      () async {
        final saved = await scope
            .read(cronControllerProvider)
            .save(_job(name: 'watched'));

        final run = scope.read(cronControllerProvider).runNow(saved);
        await Future<void>.delayed(Duration.zero);
        expect(ran, hasLength(1));

        final snapshots = <List<RunRecord>>[];
        final subscription = scope.listen(cronHistoryProvider(saved.id), (
          previous,
          next,
        ) {
          final value = next.value;
          if (value != null) snapshots.add(value);
        });
        addTearDown(subscription.close);

        await scope.pump();
        await Future<void>.delayed(Duration.zero);
        await scope.pump();
        expect(snapshots.first, hasLength(1));
        expect(snapshots.first.single.exitCode, isNull);

        gate.complete();
        await run;
        await Future<void>.delayed(Duration.zero);
        await scope.pump();

        expect(snapshots.last, hasLength(1));
        expect(snapshots.last.single.exitCode, 0);
      },
    );

    test('closing the history listener cancels only that projection', () async {
      final saved = await scope
          .read(cronControllerProvider)
          .save(_job(name: 'cancelled'));

      final subscription = scope.listen(
        cronHistoryProvider(saved.id),
        (previous, next) {},
      );
      await scope.pump();
      subscription.close();
      await scope.pump();

      // The projection was released, but the shared scheduler is still the
      // same live instance and a new subscription can start a run.
      final scheduler = scope.read(cronSchedulerProvider);
      expect(scheduler.isRunning(saved.id), isFalse);

      final run = scheduler.runNow(saved);
      expect(scheduler.isRunning(saved.id), isTrue);
      gate.complete();
      await run;
      expect(ran, hasLength(1));
    });
  });

  group('running ids projection', () {
    late AppDatabase db;
    late ProviderContainer scope;
    late Completer<void> gate;
    late Completer<void> runnerStarted;

    setUp(() {
      db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
      gate = Completer<void>();
      runnerStarted = Completer<void>();
      scope = ProviderContainer.test(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          ...cronOverrides(
            runner: (job) async {
              if (!runnerStarted.isCompleted) runnerStarted.complete();
              await gate.future;
              return const CronRunResult(exitCode: 0, output: 'done');
            },
          ),
        ],
      );
      addTearDown(scope.dispose);
      addTearDown(db.close);
    });

    test(
      'deleting an in-flight row drops its id before the runner is released',
      () async {
        final saved = await scope
            .read(cronControllerProvider)
            .save(_job(name: 'doomed'));

        final snapshots = <Set<int>>[];
        final subscription = scope.listen(cronRunningIdsProvider, (
          previous,
          next,
        ) {
          final value = next.value;
          if (value != null) snapshots.add(value);
        });
        addTearDown(subscription.close);
        await scope.pump();

        final scheduler = scope.read(cronSchedulerProvider);
        final run = scheduler.runNow(saved);
        await runnerStarted.future;
        // Hop the broadcast status event through the projection.
        await Future<void>.delayed(Duration.zero);
        await scope.pump();
        expect(scheduler.isRunning(saved.id), isTrue);
        expect(snapshots.last, contains(saved.id));

        // The delete commits while the runner is still held: membership is now
        // authoritative for the projection, so the id disappears even though
        // the scheduler still holds the run.
        await scope.read(cronControllerProvider).delete(saved.id);
        await Future<void>.delayed(Duration.zero);
        await scope.pump();
        expect(scheduler.isRunning(saved.id), isTrue);
        expect(gate.isCompleted, isFalse);
        expect(snapshots.last, isNot(contains(saved.id)));

        gate.complete();
        await run;
        await Future<void>.delayed(Duration.zero);
        await scope.pump();
        expect(snapshots.last, isEmpty);
      },
    );

    test('a store event does not re-read the whole table', () async {
      // The projection reuses the membership carried by the watched stream;
      // only the one-time seed reads the table directly.
      final store = _CountingCronJobStore([
        CronJob(id: 5, name: 'job', schedule: '@daily', command: 'echo hi'),
      ]);
      final scheduler = CronScheduler(
        store: store,
        runner: (_) async => const CronRunResult(exitCode: 0, output: ''),
      );
      addTearDown(scheduler.dispose);
      final local = ProviderContainer.test(
        overrides: [
          cronJobStoreProvider.overrideWithValue(store),
          cronSchedulerProvider.overrideWithValue(scheduler),
        ],
      );
      addTearDown(local.dispose);

      final values = <Set<int>>[];
      final subscription = local.listen(cronRunningIdsProvider, (
        previous,
        next,
      ) {
        final value = next.value;
        if (value != null) values.add(value);
      });
      addTearDown(subscription.close);
      await local.pump();
      expect(values.last, isEmpty);
      expect(store.listCalls, 1);

      store.emitMembership();
      await local.pump();
      expect(store.listCalls, 1, reason: 'membership comes from the stream');

      scheduler.start();
      scheduler.stop();
      store.emitMembership();
      await local.pump();
      expect(store.listCalls, 1, reason: 'status events use cached membership');
      expect(values.last, isEmpty);
    });
    test('projection errors propagate without closing the stream', () async {
      final store = _CountingCronJobStore([
        CronJob(id: 5, name: 'job', schedule: '@daily', command: 'echo hi'),
      ])..throwOnList = true;
      final scheduler = CronScheduler(
        store: store,
        runner: (_) async => const CronRunResult(exitCode: 0, output: ''),
      );
      addTearDown(scheduler.dispose);
      final local = ProviderContainer.test(
        overrides: [
          cronJobStoreProvider.overrideWithValue(store),
          cronSchedulerProvider.overrideWithValue(scheduler),
        ],
      );
      addTearDown(local.dispose);

      final values = <Set<int>>[];
      final errors = <Object>[];
      final subscription = local.listen(cronRunningIdsProvider, (
        previous,
        next,
      ) {
        final value = next.value;
        if (value != null) values.add(value);
        if (next.hasError) errors.add(next.error!);
      }, onError: (Object error, StackTrace stack) => errors.add(error));
      addTearDown(subscription.close);
      await local.pump();

      // The seed failed, so no empty snapshot hid it.
      expect(errors.single, isA<StateError>());
      expect(values, isEmpty);

      // The snapshot from the watched stream still corrects membership.
      store.throwOnList = false;
      store.emitMembership();
      await Future<void>.delayed(Duration.zero);
      await local.pump();
      expect(values.last, isEmpty);
    });
  });
}

/// A port double that records reads and can push membership updates.
class _CountingCronJobStore implements CronJobStore {
  _CountingCronJobStore(this.jobs);

  final List<CronJob> jobs;
  final _membership = StreamController<List<CronJob>>.broadcast();
  int listCalls = 0;
  bool throwOnList = false;

  void emitMembership() => _membership.add(List.of(jobs));

  @override
  List<CronJob> list() {
    listCalls++;
    if (throwOnList) throw StateError('seed failed');
    return List.of(jobs);
  }

  @override
  Stream<List<CronJob>> watch() => _membership.stream;

  @override
  CronJob save(CronJob job) => job;

  @override
  void delete(int id) => jobs.removeWhere((job) => job.id == id);

  @override
  bool updateRunSummary(
    int id, {
    required DateTime at,
    required String status,
    int? exitCode,
  }) => jobs.any((job) => job.id == id);
}
