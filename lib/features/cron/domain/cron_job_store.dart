import 'cron_job.dart';

/// Persistence port for committed [CronJob] configurations and their persisted
/// run summary.
///
/// Implementations live in the data layer. The scheduler depends only on this
/// interface, so it never sees SQLite rows or any other concrete adapter.
abstract interface class CronJobStore {
  /// All committed jobs in a stable order.
  List<CronJob> list();

  /// Committed jobs, including the initial snapshot.
  Stream<List<CronJob>> watch();

  /// Inserts a job with `id == 0` or updates the configuration fields of an
  /// existing job. The stored row is returned.
  CronJob save(CronJob job);

  /// Removes a job. Deleting a missing job is a no-op.
  void delete(int id);

  /// Writes only the run summary of [id].
  ///
  /// Returns `false` when no such row exists, so callers can detect a job that
  /// was deleted while a run was in flight.
  bool updateRunSummary(
    int id, {
    required DateTime at,
    required String status,
    int? exitCode,
  });
}
