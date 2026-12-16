import 'package:flutter_riverpod/misc.dart' show Override;

import '../../core/database/app_database_provider.dart';
import '../../features/cron/application/cron_scheduler.dart';
import '../../features/cron/data/cron_command_runner.dart';
import '../../features/cron/data/sqlite_cron_store.dart';
import '../../features/cron/domain/cron_run.dart';
import '../../features/cron/presentation/providers/cron_dependencies.dart';

/// Binds the Cron dependency slots to their concrete adapters.
///
/// The store comes from the root application database, and one scheduler is
/// built from that same store slot with [runner]. Composition owns its
/// lifetime through a single `ref.onDispose`, so the lifecycle sites and every
/// UI projection observe the identical instance.
///
/// Pass [runner] only from tests: production uses the shell adapter.
List<Override> cronOverrides({CronRunner runner = runCronCommand}) => [
  cronJobStoreProvider.overrideWith(
    (ref) => SqliteCronStore(ref.watch(appDatabaseProvider)),
  ),
  cronSchedulerProvider.overrideWith((ref) {
    final scheduler = CronScheduler(
      store: ref.watch(cronJobStoreProvider),
      runner: runner,
    );
    ref.onDispose(scheduler.dispose);
    return scheduler;
  }),
];
