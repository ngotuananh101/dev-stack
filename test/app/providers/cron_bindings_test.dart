import 'dart:async';

import 'package:dev_stack/app/providers/cron_bindings.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/core/database/app_database_provider.dart';
import 'package:dev_stack/features/cron/domain/cron_job.dart';
import 'package:dev_stack/features/cron/domain/cron_run.dart';
import 'package:dev_stack/features/cron/presentation/providers/cron_controller.dart';
import 'package:dev_stack/features/cron/presentation/providers/cron_dependencies.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase.openInMemory(defaultBaseDir: '/fixture'));
  tearDown(() => db.close());

  ProviderContainer createScope({
    CronRunner runner = _unusedRunner,
    AppDatabase? database,
  }) => ProviderContainer.test(
    overrides: [
      appDatabaseProvider.overrideWithValue(database ?? db),
      ...cronOverrides(runner: runner),
    ],
  );

  test('the scheduler slot is one instance shared by every reader', () {
    final scope = createScope();
    addTearDown(scope.dispose);

    expect(
      identical(
        scope.read(cronSchedulerProvider),
        scope.read(cronSchedulerProvider),
      ),
      isTrue,
    );
  });

  test('the controller is built from the same scheduler slot', () {
    final scope = createScope();
    addTearDown(scope.dispose);

    expect(
      scope.read(cronControllerProvider),
      same(scope.read(cronControllerProvider)),
    );
  });

  test('a controlled run is observed by the UI providers', () async {
    final gate = Completer<void>();
    final scope = createScope(
      runner: (_) async {
        await gate.future;
        return const CronRunResult(exitCode: 0, output: 'ok');
      },
    );
    addTearDown(scope.dispose);

    final job = await scope.read(cronControllerProvider).save(
      CronJob(name: 'nightly', schedule: '@daily', command: 'echo hi'),
    );
    expect(job.id, isNot(0));

    final running = <Set<int>>[];
    final runningSubscription = scope.listen(
      cronRunningIdsProvider,
      (previous, next) {
        final value = next.value;
        if (value != null) running.add(value);
      },
    );
    await scope.pump();
    addTearDown(runningSubscription.close);

    // The scheduler slot read by the lifecycle and by this test is the same
    // object the UI projections observe, so a controlled run started here
    // must surface in the projection.
    final scheduler = scope.read(cronSchedulerProvider);
    final runningIds = scheduler.runNow(job);
    await scope.pump();
    // runNow enters the in-flight state synchronously; give the broadcast
    // event one microtask to reach the projection.
    await Future<void>.delayed(Duration.zero);
    await scope.pump();
    expect(running.last, contains(job.id));

    gate.complete();
    await runningIds;
    // Completion is persisted before the scheduler emits its end-of-run
    // event, so allow the broadcast hop and the provider rebuild to land.
    await Future<void>.delayed(Duration.zero);
    await scope.pump();
    expect(running.last, isNot(contains(job.id)));
  });

  test('recovery-safe: a scope without the overrides does not mount Cron', () {
    // The recovery tree in DatabaseStartup builds no Cron consumer and no
    // overrides; reading a slot there stays a clear error instead of silently
    // constructing a second scheduler.
    final scope = ProviderContainer.test();
    addTearDown(scope.dispose);

    expect(() => scope.read(cronSchedulerProvider), throwsA(anything));
    expect(() => scope.read(cronJobStoreProvider), throwsA(anything));
  });
}

Future<CronRunResult> _unusedRunner(CronJob job) async =>
    const CronRunResult(exitCode: 0, output: '');
