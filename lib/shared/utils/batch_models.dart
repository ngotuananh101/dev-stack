import 'dart:async';

/// Phase of a running batch operation.
enum BatchPhase { processing, finalizing }

/// Snapshot of batch progress for the progress dialog.
class BatchProgress {
  final int current;
  final int total;
  final String currentLabel;
  final BatchPhase phase;

  const BatchProgress({
    required this.current,
    required this.total,
    required this.currentLabel,
    required this.phase,
  });

  double get fraction => total == 0 ? 0.0 : current / total;
}

/// Outcome summary of a batch operation.
class BatchResult {
  final int succeeded;
  final int skipped;
  final List<String> failed;
  final bool cancelled;

  const BatchResult({
    this.succeeded = 0,
    this.skipped = 0,
    this.failed = const [],
    this.cancelled = false,
  });
}

/// Cooperative cancellation flag shared between the UI and a batch operation.
///
/// [whenCancelled] lets a blocking adapter (for example a download) abort as
/// soon as the flag flips instead of polling [isCancelled].
class CancelToken {
  bool _cancelled = false;
  Completer<void>? _whenCancelled;

  bool get isCancelled => _cancelled;

  Future<void> get whenCancelled {
    if (_cancelled) return Future<void>.value();
    return (_whenCancelled ??= Completer<void>()).future;
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final completer = _whenCancelled;
    if (completer != null && !completer.isCompleted) completer.complete();
  }
}
