import 'dart:async';
import 'dart:io';

import '../../../core/services/background_process.dart';
import '../application/tunnel_process.dart';

typedef TunnelProcessHostStarter =
    Future<Process> Function(
      String executable,
      List<String> arguments, {
      ProcessStartMode mode,
    });

/// Adapts the existing managed desktop process wrapper to the tunnel port.
final class TunnelProcessAdapter {
  TunnelProcessAdapter({
    TunnelProcessHostStarter? startHost,
    Future<void> Function(ManagedBackgroundProcess process)? stopManaged,
  }) : _startHost = startHost ?? _defaultStart,
       _stopManaged = stopManaged ?? BackgroundProcess.stopManaged;

  final TunnelProcessHostStarter _startHost;
  final Future<void> Function(ManagedBackgroundProcess process) _stopManaged;

  static Future<Process> _defaultStart(
    String executable,
    List<String> arguments, {
    ProcessStartMode mode = ProcessStartMode.normal,
  }) {
    return Process.start(executable, arguments, mode: mode);
  }

  Future<TunnelProcess> start(String executable, List<String> arguments) async {
    final host = await _startHost(executable, arguments);
    return _ManagedTunnelProcess(
      ManagedBackgroundProcess.wrap(host),
      _stopManaged,
    );
  }
}

final class _ManagedTunnelProcess implements TunnelProcess {
  _ManagedTunnelProcess(this._process, this._stopManaged);

  final ManagedBackgroundProcess _process;
  final Future<void> Function(ManagedBackgroundProcess process) _stopManaged;

  @override
  Future<int> get childPid => _process.childPid;

  @override
  Stream<List<int>> get stdout => _process.stdout;

  @override
  Stream<List<int>> get stderr => _process.stderr;

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  Future<void> stop() => _stopManaged(_process);
}
