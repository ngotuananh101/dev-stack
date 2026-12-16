import 'dart:async';

/// A live tunnel child process owned by the runtime.
///
/// Implementations stop the exact process handle they wrap; callers never
/// search the host process table by PID.
abstract interface class TunnelProcess {
  Future<int> get childPid;

  Stream<List<int>> get stdout;

  Stream<List<int>> get stderr;

  Future<int> get exitCode;

  Future<void> stop();
}

typedef TunnelSpawner =
    Future<TunnelProcess> Function(String executable, List<String> arguments);

/// A start/download cancellation boundary that does not depend on Dio.
abstract interface class TunnelCancellation {
  bool get isCancelled;

  Future<String> get whenCancelled;

  void cancel([String reason]);
}
