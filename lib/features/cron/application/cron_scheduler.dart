import 'dart:async';

import '../domain/cron_expression.dart';
import '../domain/cron_job.dart';
import '../domain/cron_job_store.dart';
import '../domain/cron_run.dart';

/// Runs enabled [CronJob]s on their schedule, in-app only.
///
/// A single `Timer.periodic` calls [tick]; each tick fires every enabled job
/// whose next occurrence has arrived. A job whose previous run is still in
/// flight is skipped, so a long-running command can never stack. History is a
/// RAM ring buffer of [historyLimit] records per job — nothing is persisted
/// beyond the job's own last-run fields.
///
/// Jobs missed while the app was closed are not back-filled: the first time a
/// job is seen its next occurrence is computed forward from "now".
///
/// Plain Dart: the store and the command runner are injected ports, so this
/// workflow owns timer, status and history rules without touching SQLite,
/// shell processes or Flutter.
class CronScheduler {
  final CronJobStore store;
  final CronRunner runner;
  final DateTime Function() _clock;
  final Duration interval;

  /// Maximum run records retained per job (RAM only).
  final int historyLimit = 20;

  final Map<int, DateTime?> _nextRuns = {};
  final Map<int, String> _nextRunSchedules = {};
  final Set<int> _running = {};
  final Map<int, List<RunRecord>> _history = {};
  final StreamController<int> _statusController =
      StreamController<int>.broadcast();

  Timer? _timer;
  bool _ticking = false;
  bool _disposed = false;

  CronScheduler({
    required this.store,
    required this.runner,
    DateTime Function()? clock,
    this.interval = const Duration(seconds: 30),
  }) : _clock = clock ?? DateTime.now;

  Stream<int> get statusStream => _statusController.stream;

  bool isRunning(int jobId) => _running.contains(jobId);

  List<RunRecord> historyFor(int jobId) =>
      List.unmodifiable(_history[jobId] ?? const <RunRecord>[]);

  void _notify(int jobId) {
    if (!_statusController.isClosed) _statusController.add(jobId);
  }

  void start() {
    if (_disposed) return;
    _timer?.cancel();
    _timer = Timer.periodic(interval, (_) => unawaited(tick()));
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// Writes only run metadata, not the configuration snapshot used to run.
  Future<bool> _persistRunState(
    CronJob job, {
    DateTime? lastRunAt,
    String? lastStatus,
    int? lastExitCode,
    bool setExitCode = false,
  }) async {
    if (lastRunAt != null) job.lastRunAt = lastRunAt;
    if (lastStatus != null) job.lastStatus = lastStatus;
    if (setExitCode) job.lastExitCode = lastExitCode;

    return store.updateRunSummary(
      job.id,
      at: job.lastRunAt!,
      status: job.lastStatus!,
      exitCode: job.lastExitCode,
    );
  }

  void _retireDeletedJob(int jobId) {
    _history.remove(jobId);
    _nextRuns.remove(jobId);
    _nextRunSchedules.remove(jobId);
  }

  /// One scheduler pass: fire every due, enabled job. Called by the periodic
  /// timer and directly by tests.
  Future<void> tick() async {
    if (_disposed || _ticking) return;
    _ticking = true;
    try {
      final now = _clock();
      final jobs = store.list();

      final liveIds = <int>{};
      for (final job in jobs) {
        liveIds.add(job.id);
        if (!job.enabled) continue;
        if (!CronExpression.isValid(job.schedule)) continue;

        final expr = CronExpression.parse(job.schedule);
        // Recompute when the schedule has changed since the cache was seeded
        // (first sighting, or an edit). Without this an edited schedule would
        // be ignored forever, and an unsatisfiable expression would cache
        // `null` permanently.
        if (_nextRunSchedules[job.id] != job.schedule) {
          _nextRuns[job.id] = expr.nextOccurrence(now);
          _nextRunSchedules[job.id] = job.schedule;
        }
        final next = _nextRuns[job.id];
        if (next == null) continue; // unsatisfiable schedule
        if (now.isBefore(next)) continue;

        // Advance past this occurrence before running, so a run that outlives
        // its interval cannot queue up a backlog of missed firings.
        _nextRuns[job.id] = expr.nextOccurrence(now);

        if (_running.contains(job.id)) continue; // no overlap

        // Fire without awaiting: a long-running command must not stall the
        // other due jobs in this same pass (the `_ticking` guard would
        // otherwise make the next periodic tick a no-op for its whole
        // duration). Per-job no-overlap is enforced by `_running`.
        unawaited(_execute(job));
      }

      // Drop bookkeeping for jobs that no longer exist.
      _nextRuns.removeWhere((id, _) => !liveIds.contains(id));
      _nextRunSchedules.removeWhere((id, _) => !liveIds.contains(id));
      _history.removeWhere((id, _) => !liveIds.contains(id));
    } finally {
      _ticking = false;
    }
  }

  /// Runs [job] immediately, ignoring its schedule. No-op if it is already
  /// running.
  Future<void> runNow(CronJob job) async {
    if (_running.contains(job.id)) return;
    await _execute(job);
  }

  Future<void> _execute(CronJob job) async {
    _running.add(job.id);
    _notify(job.id);

    final startedAt = _clock();
    final record = RunRecord(startedAt: startedAt, output: '');
    _appendHistory(job.id, record);
    // A copy so the in-flight record can be replaced on completion.
    final index = _history[job.id]?.indexOf(record) ?? -1;

    final startedPersisted = await _persistRunState(
      job,
      lastRunAt: startedAt,
      lastStatus: 'running',
    );
    if (!startedPersisted) {
      _running.remove(job.id);
      _retireDeletedJob(job.id);
      _notify(job.id);
      return;
    }

    CronRunResult result;
    try {
      result = await runner(job);
    } catch (e) {
      result = CronRunResult(exitCode: -1, output: 'Failed to run: $e');
    }

    final finishedAt = _clock();
    final success = result.exitCode == 0;

    // The scheduler may have been disposed while the run was in flight, which
    // wipes the history this run writes its result into. Writing to it now
    // would throw on a null entry, so the result is dropped instead.
    final history = _history[job.id];
    if (history != null && index >= 0 && index < history.length) {
      history[index] = RunRecord(
        startedAt: startedAt,
        finishedAt: finishedAt,
        exitCode: result.exitCode,
        output: result.output,
      );
    }

    _running.remove(job.id);

    final finishedPersisted = await _persistRunState(
      job,
      lastStatus: success ? 'success' : 'failed',
      lastExitCode: result.exitCode,
      setExitCode: true,
    );
    if (!finishedPersisted) {
      _retireDeletedJob(job.id);
    }

    _notify(job.id);
  }

  void _appendHistory(int jobId, RunRecord record) {
    final list = _history.putIfAbsent(jobId, () => <RunRecord>[]);
    list.insert(0, record); // newest first
    while (list.length > historyLimit) {
      list.removeLast();
    }
  }

  void dispose() {
    _disposed = true;
    stop();
    _running.clear();
    _history.clear();
    _nextRuns.clear();
    _nextRunSchedules.clear();
    if (!_statusController.isClosed) _statusController.close();
  }
}
