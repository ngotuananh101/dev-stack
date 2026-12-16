import 'dart:async';
import 'dart:io';

import 'package:dev_stack/features/tunnels/application/tunnel_binaries.dart';
import 'package:dev_stack/features/tunnels/application/tunnel_process.dart';

class ReadyTunnelBinaries implements TunnelBinaries {
  @override
  String getBinaryPath(String provider) => 'fixture-$provider';

  @override
  Future<bool> isBinaryDownloaded(String provider) async => true;

  @override
  Future<void> downloadBinary(
    String provider, {
    void Function(double)? onProgress,
    TunnelCancellation? cancellation,
  }) async => throw StateError('Unexpected tunnel download: $provider');
}

class FakeTunnelProcess implements TunnelProcess {
  FakeTunnelProcess(this.pid);

  final int pid;

  final StreamController<List<int>> stdoutController =
      StreamController<List<int>>.broadcast();
  final StreamController<List<int>> stderrController =
      StreamController<List<int>>.broadcast();
  final Completer<int> exitCodeCompleter = Completer<int>();

  int stopCount = 0;
  bool get stopped => stopCount > 0;

  @override
  Future<int> get childPid async => pid;

  @override
  Stream<List<int>> get stdout => stdoutController.stream;

  @override
  Stream<List<int>> get stderr => stderrController.stream;

  @override
  Future<int> get exitCode => exitCodeCompleter.future;

  @override
  Future<void> stop() async {
    stopCount++;
  }

  void emitStdout(List<int> bytes) => stdoutController.add(bytes);

  void emitStderr(List<int> bytes) => stderrController.add(bytes);

  Future<void> finish(int code) async {
    if (!exitCodeCompleter.isCompleted) exitCodeCompleter.complete(code);
    await stdoutController.close();
    await stderrController.close();
  }
}

class FakeTunnelCancellation implements TunnelCancellation {
  final Completer<String> _completer = Completer<String>();
  bool _cancelled = false;
  String? reason;

  @override
  bool get isCancelled => _cancelled;

  @override
  Future<String> get whenCancelled => _completer.future;

  @override
  void cancel([String reason = 'cancelled']) {
    if (_cancelled) return;
    _cancelled = true;
    this.reason = reason;
    _completer.complete(reason);
  }
}

class FakeDartTunnelProcess implements Process {
  FakeDartTunnelProcess({required this.pid});

  @override
  final int pid;

  final StreamController<List<int>> stdoutController =
      StreamController<List<int>>.broadcast();
  final StreamController<List<int>> stderrController =
      StreamController<List<int>>.broadcast();
  final Completer<int> exitCodeCompleter = Completer<int>();
  final List<ProcessSignal> killSignals = [];

  @override
  late final Stream<List<int>> stdout = stdoutController.stream;

  @override
  late final Stream<List<int>> stderr = stderrController.stream;

  @override
  Future<int> get exitCode => exitCodeCompleter.future;

  @override
  IOSink get stdin => throw UnsupportedError('stdin is not used by tunnels');

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killSignals.add(signal);
    return true;
  }

  void emitStdout(List<int> bytes) => stdoutController.add(bytes);

  void emitStderr(List<int> bytes) => stderrController.add(bytes);

  Future<void> finish(int code) async {
    if (!exitCodeCompleter.isCompleted) exitCodeCompleter.complete(code);
    await stdoutController.close();
    await stderrController.close();
  }
}
