import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/cron_scheduler.dart';
import '../../domain/cron_job.dart';
import '../../domain/cron_job_store.dart';
import '../../domain/cron_run.dart';
import 'cron_dependencies.dart';

/// Presentation-facing state and actions for the Cron feature.
///
/// Widgets import this module only. It exposes read-only projections and
/// intents, and deliberately does not re-export the dependency slots: the
/// concrete store and scheduler are bound once by the app composition.
///
/// The controller never copies process ownership: [CronScheduler] still owns
/// timers, run state and history, and the projections only observe it.

/// Committed configurations, including the initial snapshot.
final cronJobsProvider = StreamProvider<List<CronJob>>(
  (ref) => ref.watch(cronJobStoreProvider).watch(),
);

/// The set of job ids with a run in flight.
///
/// Membership comes from the committed store only: the initial snapshot seeds
/// it and every later commit updates it. Scheduler status events then intersect
/// that membership with the scheduler's live run state, so a scheduler event
/// costs no database read. This also means deleting a job removes its id as
/// soon as the delete commits, even while its runner is still held.
final cronRunningIdsProvider = StreamProvider<Set<int>>((ref) {
  final scheduler = ref.watch(cronSchedulerProvider);
  final store = ref.watch(cronJobStoreProvider);

  late final StreamController<Set<int>> controller;
  final subscriptions = <StreamSubscription<Object?>>[];
  var members = <int>{};

  void emit() {
    if (controller.isClosed || !controller.hasListener) return;
    final next = <int>{
      for (final id in members)
        if (scheduler.isRunning(id)) id,
    };
    controller.add(next);
  }

  void cancelSubscriptions() {
    for (final subscription in subscriptions) {
      unawaited(subscription.cancel());
    }
    subscriptions.clear();
  }

  // The stream stays single-subscription. Its producers are opened on listen
  // and torn down on cancel, so a disposed scope genuinely stops observing the
  // store and the scheduler; `onCancel` never runs concurrently with the
  // dispose below because the controller has no listener left by then.
  controller = StreamController<Set<int>>(
    onListen: () {
      // Seed once so the first status event is already correct; later
      // membership reads happen only when the store commits.
      var seeded = true;
      try {
        members = {for (final job in store.list()) job.id};
      } catch (error, stack) {
        seeded = false;
        controller.addError(error, stack);
      }
      subscriptions.add(
        store.watch().listen(
          (jobs) {
            members = {for (final job in jobs) job.id};
            emit();
          },
          onError: (Object error, StackTrace stack) {
            if (!controller.isClosed) controller.addError(error, stack);
          },
        ),
      );
      subscriptions.add(
        scheduler.statusStream.listen(
          (_) => emit(),
          onError: (Object error, StackTrace stack) {
            if (!controller.isClosed) controller.addError(error, stack);
          },
        ),
      );
      // A failed seed is followed by the store's snapshot, which corrects the
      // membership; emitting an empty set now would hide the error.
      if (seeded) emit();
    },
    onCancel: cancelSubscriptions,
  );

  ref.onDispose(() {
    cancelSubscriptions();
    unawaited(controller.close());
  });

  return controller.stream;
});

/// Recent runs for one job, newest first.
///
/// The scheduler only exposes a pull-style snapshot, so the projection reads
/// it on the initial event and then on every status event. The listener filters
/// by job id and cancels its own subscription; closing the projection cancels
/// only this listener, never the shared scheduler.
final cronHistoryProvider = StreamProvider.autoDispose
    .family<List<RunRecord>, int>((ref, jobId) {
      final scheduler = ref.watch(cronSchedulerProvider);

      late final StreamController<List<RunRecord>> controller;

      void emit() {
        if (!controller.isClosed) {
          controller.add(scheduler.historyFor(jobId));
        }
      }

      late final StreamSubscription<int> subscription;

      // Subscribe before emitting the first snapshot: a run that finishes
      // between the snapshot read and the subscription would otherwise be lost.
      controller = StreamController<List<RunRecord>>(
        onListen: () {
          subscription = scheduler.statusStream.listen((id) {
            if (id == jobId) emit();
          });
          ref.onDispose(subscription.cancel);
          emit();
        },
        onCancel: () => subscription.cancel(),
      );

      ref.onDispose(() {
        if (!controller.isClosed) controller.close();
      });

      return controller.stream;
    });

/// Coordinates the Cron workflows used by presentation.
///
/// It reads the dependency slots from the composition and never reaches for a
/// concrete adapter.
class CronController {
  CronController(this._store, this._scheduler);

  final CronJobStore _store;
  final CronScheduler _scheduler;

  /// Saves the configuration fields of [job] and returns the stored row with
  /// its assigned id.
  ///
  /// A stale snapshot keeps the id of the row it was opened from; the store's
  /// update leaves any run summary written after the form opened untouched.
  /// Saving a row that no longer exists throws the store's missing-row error
  /// instead of inserting a new row.
  Future<CronJob> save(CronJob job) async => _store.save(job);

  Future<void> delete(int id) async => _store.delete(id);

  /// Writes the enabled flag of [job] and keeps the caller's copy in step.
  ///
  /// The enabled state is the one configuration field a row action changes,
  /// so it lives here rather than in the page. The write is otherwise the same
  /// as before: failure propagates to the caller's error dialog.
  Future<void> setEnabled(CronJob job, bool enabled) async {
    job.enabled = enabled;
    _store.save(job);
  }

  Future<void> runNow(CronJob job) => _scheduler.runNow(job);
}

final cronControllerProvider = Provider<CronController>(
  (ref) => CronController(
    ref.watch(cronJobStoreProvider),
    ref.watch(cronSchedulerProvider),
  ),
);
