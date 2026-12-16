import 'dart:async';

/// Filters certificate-status changes down to the transitions that must
/// reconfigure the installed webservers.
///
/// The previous MainScreen listener observed the runtime SSL status (an
/// `AsyncValue<bool>`), not the persisted Settings row. Its rules were: the
/// first data frame, any loading/error frame, and a repeated emission of the
/// same bool never reconfigured anything, while one change between two
/// adjacent known different bools ran exactly one installer pass. A loading or
/// error frame breaks adjacency, so a later known value is a fresh baseline.
/// This class keeps that behavior without widgets or providers, so it is
/// fake-testable.
final class SslTransitionEffect {
  SslTransitionEffect({required this.reconfigure});

  /// One existing installer pass over the installed webservers, unchanged.
  final Future<void> Function() reconfigure;

  bool? _last;
  bool _hasBaseline = false;

  /// The last known status value, for tests.
  bool? get lastKnown => _last;

  /// Feeds one certificate-status emission: a known bool for a data frame, or
  /// null for a loading/error frame. Null breaks adjacency without setting a
  /// baseline, so the next known bool never triggers a pass by itself.
  void update(bool? next) {
    if (next == null) {
      _hasBaseline = false;
      return;
    }
    final previous = _last;
    final hadBaseline = _hasBaseline;
    _last = next;
    _hasBaseline = true;
    if (!hadBaseline || previous == next) return;
    unawaited(reconfigure());
  }
}
