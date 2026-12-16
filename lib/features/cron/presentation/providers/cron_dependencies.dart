import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/cron_scheduler.dart';
import '../../domain/cron_job_store.dart';

/// Dependency slots for the Cron feature.
///
/// The slots name only the domain/application contract: no SQLite store, shell
/// runner or other concrete adapter appears here. Composition binds them (see
/// `lib/app/providers/cron_bindings.dart`), and the desktop lifecycle wiring in
/// `lib/app/providers/desktop_bindings.dart` reads the scheduler slot so it
/// shares the one instance the UI observes. `lib/main.dart` keeps it alive.
///
/// Presentation pages and widgets must not import this module; they use
/// `cron_controller.dart`, which exposes projections and actions without
/// re-exporting the slots.

/// Storage slot. Bound by composition.
final cronJobStoreProvider = Provider<CronJobStore>((ref) {
  throw StateError(
    'cronJobStoreProvider must be bound by the app composition '
    '(cronOverrides).',
  );
});

/// The single scheduler slot. Bound by composition.
final cronSchedulerProvider = Provider<CronScheduler>((ref) {
  throw StateError(
    'cronSchedulerProvider must be bound by the app composition '
    '(cronOverrides).',
  );
});
