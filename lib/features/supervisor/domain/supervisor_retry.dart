import 'supervisor_program.dart';

/// Records an exit in the rolling window of process uptime. Returns the next
/// backoff, or null when the restart budget is exhausted.
Duration? nextSupervisorRetry(
  SupervisorProgram program,
  List<Duration> attempts,
  Duration uptime,
) {
  // Record exits on a cumulative runtime clock. Otherwise the watchdog's own
  // delays (62s for five default retries) erase earlier exits.
  final previous = attempts.lastOrNull ?? Duration.zero;
  final elapsed = previous + (uptime.isNegative ? Duration.zero : uptime);
  final cutoff = elapsed - Duration(seconds: program.restartWindowSeconds);
  attempts.removeWhere((at) => at < cutoff);
  attempts.add(elapsed);
  if (attempts.length > program.maxRestarts) return null;
  final shift = (attempts.length - 1).clamp(0, 9);
  final seconds = program.restartDelaySeconds.clamp(0, 60) * (1 << shift);
  return Duration(seconds: seconds.clamp(0, 60));
}
