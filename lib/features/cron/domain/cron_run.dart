import 'cron_job.dart';

/// Outcome of one cron run.
class CronRunResult {
  final int exitCode;
  final String output;
  const CronRunResult({required this.exitCode, required this.output});
}

/// One entry in a job's in-memory run history.
class RunRecord {
  final DateTime startedAt;
  final DateTime? finishedAt;
  final int? exitCode; // null while the run is in flight
  final String output;

  const RunRecord({
    required this.startedAt,
    this.finishedAt,
    this.exitCode,
    this.output = '',
  });
}

/// Executes one [CronJob]. The data layer supplies the real shell adapter;
/// tests and inner workflows can substitute a fake.
typedef CronRunner = Future<CronRunResult> Function(CronJob job);
