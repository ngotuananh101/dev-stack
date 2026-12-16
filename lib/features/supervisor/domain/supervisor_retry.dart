import 'supervisor_program.dart';

/// Records an exit in the rolling window and returns the next backoff, or
/// null when the restart budget is exhausted.
Duration? nextSupervisorRetry(
  SupervisorProgram program,
  List<DateTime> attempts,
  DateTime now,
) {
  final cutoff = now.subtract(Duration(seconds: program.restartWindowSeconds));
  attempts.removeWhere((at) => at.isBefore(cutoff));
  attempts.add(now);
  if (attempts.length > program.maxRestarts) return null;
  final shift = (attempts.length - 1).clamp(0, 9);
  final seconds = program.restartDelaySeconds.clamp(0, 60) * (1 << shift);
  return Duration(seconds: seconds.clamp(0, 60));
}
