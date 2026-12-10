import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/database/app_database_provider.dart';
import 'sqlite_cron_store.dart';
import '../domain/cron_job.dart';
import 'cron_scheduler_service.dart';

/// Committed configurations, including the initial snapshot.
final cronJobsProvider = StreamProvider<List<CronJob>>(
  (ref) => SqliteCronStore(ref.watch(appDatabaseProvider)).watch(),
);

/// The set of job ids with a run in flight, following the scheduler's stream.
final cronRunStateProvider = NotifierProvider<CronRunStateNotifier, Set<int>>(
  CronRunStateNotifier.new,
);

class CronRunStateNotifier extends Notifier<Set<int>> {
  late CronSchedulerService _scheduler;
  StreamSubscription<int>? _subscription;

  @override
  Set<int> build() {
    _scheduler = ref.watch(cronSchedulerProvider);
    _subscription = _scheduler.statusStream.listen((id) {
      final next = {...state};
      if (_scheduler.isRunning(id)) {
        next.add(id);
      } else {
        next.remove(id);
      }
      state = next;
    });
    ref.onDispose(() {
      _subscription?.cancel();
      _subscription = null;
    });
    return const {};
  }
}

/// Saves a configuration and exposes the assigned ID to form callers.
class CronJobsRepository {
  final SqliteCronStore _store;
  CronJobsRepository(this._store);

  static bool isNew(CronJob row) => row.id == 0;

  Future<void> save(CronJob row) async {
    row.id = _store.save(row).id;
  }

  Future<void> delete(int id) async => _store.delete(id);
}

final cronRepositoryProvider = Provider<CronJobsRepository>(
  (ref) => CronJobsRepository(SqliteCronStore(ref.watch(appDatabaseProvider))),
);
