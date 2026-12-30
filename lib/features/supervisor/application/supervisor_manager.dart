import 'dart:async';
import 'dart:convert';

import '../../../core/utils/circular_log_buffer.dart';
import '../domain/supervisor_process.dart';
import '../domain/supervisor_program.dart';
import '../domain/supervisor_program_store.dart';
import '../domain/supervisor_retry.dart';
import '../domain/supervisor_status.dart';

/// Owns process sessions and watchdog decisions. All host effects are injected.
final class SupervisorManager {
  final SupervisorProgramStore _store;
  final SupervisorSpawner _spawner;
  final SupervisorTreeKiller _treeKiller;
  final SupervisorTreeKillerSync _treeKillerSync;
  final bool Function(String) _directoryExists;
  final SupervisorLogOpener _openLog;
  final DateTime Function() _now;
  final Future<void> Function(Duration) _delay;
  final Future<void> Function(String) _reportError;

  final Map<int, _Session> _sessions = {};
  final Map<int, Future<void>> _deletions = {};
  final Map<int, SupervisorStatus> _statuses = {};
  final Map<int, List<Duration>> _restartTimes = {};
  final _statusController = StreamController<int>.broadcast();
  bool _closed = false;

  SupervisorManager({
    required this._store,
    required this._spawner,
    required this._treeKiller,
    required this._treeKillerSync,
    required this._directoryExists,
    required this._openLog,
    required this._now,
    required this._delay,
    required this._reportError,
  });

  Stream<int> get statusStream => _statusController.stream;
  SupervisorStatus statusOf(int id) =>
      _statuses[id] ?? SupervisorStatus.stopped;
  Map<int, SupervisorStatus> get statuses => Map.unmodifiable(_statuses);

  bool isRunning(int id) => statusOf(id) == SupervisorStatus.running;

  int? getPid(int id) {
    final session = _sessions[id];
    return session == null || session.exited || !session.published
        ? null
        : session.process?.pid;
  }

  List<String> getLogBuffer(int id) => _sessions[id]?.buffer.lines ?? [];
  Stream<String> getLogStream(int id) =>
      _sessions[id]?.logs.stream ?? const Stream.empty();
  void clearLogs(int id) => _sessions[id]?.buffer.clear();

  bool _owns(_Session session) => identical(_sessions[session.id], session);
  bool _active(_Session session) =>
      !_closed && !session.cancelled.isCompleted && _owns(session);

  void _setStatus(int id, SupervisorStatus status) {
    _statuses[id] = status;
    if (!_statusController.isClosed) _statusController.add(id);
  }

  Future<bool> start(SupervisorProgram program) => _start(program);

  Future<bool> _start(SupervisorProgram program, {bool retry = false}) async {
    if (_closed ||
        _deletions.containsKey(program.id) ||
        (!retry && (!program.enabled || program.command.trim().isEmpty))) {
      return false;
    }
    final id = program.id;
    final previous = _sessions[id];
    if (previous != null) {
      if (previous.stopping != null) return false;
      if (!previous.started.isCompleted) return previous.started.future;
      if (isRunning(id)) return true;
    }
    if (!retry) _validateWorkingDirectory(program);

    final session = _Session(id);
    _sessions[id] = session;
    _setStatus(id, SupervisorStatus.starting);
    if (!retry) _restartTimes.remove(id);
    unawaited(_startSession(program, session, previous, retry: retry));
    return session.started.future;
  }

  Future<void> _startSession(
    SupervisorProgram program,
    _Session session,
    _Session? previous, {
    required bool retry,
  }) async {
    if (previous != null) {
      previous.cancel();
      await _release(previous);
    }
    if (!_active(session)) {
      await _release(session);
      session.started.complete(false);
      return;
    }
    await _launch(program, session, retry: retry);
  }

  void _validateWorkingDirectory(SupervisorProgram program) {
    if (program.workingDir.isNotEmpty &&
        !_directoryExists(program.workingDir)) {
      throw StateError(
        'Working directory does not exist: ${program.workingDir}',
      );
    }
  }

  Future<void> _launch(
    SupervisorProgram program,
    _Session session, {
    required bool retry,
  }) async {
    try {
      if (retry) {
        // Cleanup can outlast a config edit. Use the current row at launch.
        final latest = _store.get(session.id);
        if (latest == null ||
            !latest.enabled ||
            !latest.autoRestart ||
            latest.command.trim().isEmpty) {
          _sessions.remove(session.id);
          _setStatus(session.id, SupervisorStatus.stopped);
          await _release(session);
          session.started.complete(false);
          return;
        }
        program = latest;
        _validateWorkingDirectory(program);
      }
      session.sink = _openLog(program);
    } catch (error, stackTrace) {
      _sessions.remove(session.id);
      _setStatus(session.id, SupervisorStatus.fatal);
      await _release(session);
      if (retry) {
        if (!_closed) {
          unawaited(
            _diagnose(
              'Failed to restart supervised program ${program.name}: $error',
            ),
          );
        }
        session.started.complete(false);
      } else {
        session.started.completeError(error, stackTrace);
      }
      return;
    }

    final SupervisedProcess process;
    try {
      process = await _spawner(program);
    } catch (error) {
      if (_active(session)) {
        _setStatus(session.id, SupervisorStatus.fatal);
        unawaited(
          _diagnose(
            'Failed to start supervised program ${program.name}: $error',
          ),
        );
      }
      await _release(session);
      // A pending stop owns removal and its final state transition.
      if (_active(session)) _sessions.remove(session.id);
      session.started.complete(false);
      return;
    }

    session.process = process;
    _attachOutput(session, process);
    unawaited(_observeExit(session, process));
    if (_closed) {
      // Shutdown cannot signal a process whose handle has not been delivered.
      _killImmediately(session);
      await _release(session);
    } else if (_active(session)) {
      session.published = true;
      _setStatus(session.id, SupervisorStatus.running);
    }
    session.started.complete(session.published);
  }

  void _attachOutput(_Session session, SupervisedProcess process) {
    var remaining = 2;
    void drained() {
      if (--remaining == 0 && session.exited) unawaited(_closeSink(session));
      if (remaining == 0) session.outputDrained = true;
    }

    StreamSubscription<String> listen(Stream<List<int>> bytes, String prefix) =>
        bytes
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .listen(
              (line) {
                if (session.logs.isClosed) return;
                final message = '$prefix$line';
                session.addLine(message);
                session.sink?.writeLine(_now(), message);
              },
              onDone: drained,
              onError: (Object error) {
                unawaited(
                  _diagnose('Failed to read supervised process output: $error'),
                );
              },
            );
    session.output.addAll([
      listen(process.stdout, ''),
      listen(process.stderr, '[ERROR] '),
    ]);
  }

  Future<void> _observeExit(_Session session, SupervisedProcess process) async {
    final startedAt = _now();
    int? code;
    try {
      code = await process.exitCode;
    } catch (_) {
      // Preserve the generic exit line when the OS did not supply a code.
    }
    session.exited = true;
    if (session.outputDrained) unawaited(_closeSink(session));
    if (!_active(session)) return;
    session.addLine(
      code == null
          ? '[Process exited unexpectedly]'
          : '[Process exited with code $code]',
    );
    try {
      await _watchdog(session, _now().difference(startedAt));
    } catch (error) {
      if (_active(session)) _setStatus(session.id, SupervisorStatus.fatal);
      if (!_closed && !session.cancelled.isCompleted) {
        await _diagnose(
          'Failed to restart supervised program ${session.id}: $error',
        );
      }
    }
  }

  Future<void> _watchdog(_Session session, Duration uptime) async {
    final id = session.id;
    final current = _store.get(id);
    if (current == null || !current.enabled || !current.autoRestart) {
      _setStatus(id, SupervisorStatus.stopped);
      return;
    }
    final times = _restartTimes.putIfAbsent(id, () => []);
    final delay = nextSupervisorRetry(current, times, uptime);
    if (delay == null) {
      session.addLine(
        'Exceeded max restarts (${current.maxRestarts}) in '
        '${current.restartWindowSeconds}s of runtime — giving up',
      );
      _setStatus(id, SupervisorStatus.fatal);
      return;
    }
    _setStatus(id, SupervisorStatus.restarting);
    // Yield even at zero delay so an immediately exiting child cannot race its
    // pending start completion; cancellation wakes waits for this session only.
    await Future.any([
      if (delay > Duration.zero) _delay(delay) else Future<void>.value(),
      session.cancelled.future,
    ]);
    if (!_active(session)) return;
    final latest = _store.get(id);
    if (latest == null ||
        !latest.enabled ||
        !latest.autoRestart ||
        latest.command.trim().isEmpty) {
      _setStatus(id, SupervisorStatus.stopped);
      return;
    }
    await _start(latest, retry: true);
  }

  Future<bool> stop(int id) async {
    final session = _sessions[id];
    if (session == null) {
      _setStatus(id, SupervisorStatus.stopped);
      return false;
    }
    final stopping = session.stopping;
    if (stopping != null) return stopping.future;
    final result = session.stopping = Completer<bool>();
    session.cancel();
    _setStatus(id, SupervisorStatus.stopping);
    unawaited(_finishStop(session, result));
    return result.future;
  }

  Future<void> _finishStop(_Session session, Completer<bool> result) async {
    try {
      await session.started.future;
      final process = session.process;
      if (_owns(session) && process != null && !session.exited) {
        await _treeKiller(process.pid);
        session.exited = true;
      }
      await _release(session);
      if (_owns(session)) {
        _sessions.remove(session.id);
        _restartTimes.remove(session.id);
        _setStatus(session.id, SupervisorStatus.stopped);
      }
      result.complete(true);
    } catch (error, stackTrace) {
      session.stopping = null;
      if (_owns(session)) {
        _setStatus(
          session.id,
          session.exited ? SupervisorStatus.stopped : SupervisorStatus.running,
        );
      }
      result.completeError(error, stackTrace);
    }
  }

  Future<bool> restart(SupervisorProgram program) async {
    final id = program.id;
    if (_deletions.containsKey(id)) return false;
    await stop(id);
    return start(program);
  }

  Future<void> delete(int id) {
    final pending = _deletions[id];
    if (pending != null) return pending;
    final result = Completer<void>();
    _deletions[id] = result.future;
    unawaited(_finishDeletion(id, result));
    return result.future;
  }

  Future<void> _finishDeletion(int id, Completer<void> result) async {
    try {
      await stop(id);
      _store.delete(id);
      result.complete();
    } catch (error, stackTrace) {
      result.completeError(error, stackTrace);
    } finally {
      _deletions.remove(id);
    }
  }

  Future<void> startAll() => _startPrograms(autoStartOnly: false);
  Future<void> startAutoStart() => _startPrograms(autoStartOnly: true);

  Future<void> _startPrograms({required bool autoStartOnly}) async {
    if (_closed) return;
    final programs = autoStartOnly
        ? _store.listAutoStartEnabled()
        : _store.list();
    for (final program in programs) {
      if (_closed) return;
      if (!program.enabled || (autoStartOnly && !program.autoStart)) continue;
      try {
        await start(program);
      } catch (error) {
        final action = autoStartOnly
            ? 'Auto-start failed for'
            : 'Failed to start';
        await _diagnose('$action ${program.name}: $error');
      }
    }
  }

  Future<void> stopAll() async {
    for (final id in _sessions.keys.toList()) {
      await stop(id);
    }
  }

  void shutdown() {
    if (_closed) return;
    _closed = true;
    final sessions = _sessions.values.toList();
    _sessions.clear();
    _restartTimes.clear();
    for (final session in sessions) {
      session.cancel();
      _killImmediately(session);
      _setStatus(session.id, SupervisorStatus.stopped);
      if (session.process != null || session.started.isCompleted) {
        unawaited(_release(session));
      } else {
        unawaited(_closeSink(session));
      }
    }
  }

  void _killImmediately(_Session session) {
    final process = session.process;
    if (process == null || session.exited) return;
    try {
      _treeKillerSync(process.pid);
      session.exited = true;
    } catch (error) {
      unawaited(
        _diagnose('Failed to stop supervised process ${process.pid}: $error'),
      );
    }
  }

  Future<void> _diagnose(String message) async {
    try {
      await _reportError(message);
    } catch (_) {
      // Diagnostics must not change lifecycle outcomes.
    }
  }

  Future<void> _closeSink(_Session session) => session.sink == null
      ? Future<void>.value()
      : session.sinkClosing ??= _ignoreFailure(session.sink!.close);

  Future<void> _release(_Session session) =>
      session.releasing ??= _releaseOutput(session);

  Future<void> _releaseOutput(_Session session) async {
    // Broadcast close waits for paused listeners. Do not let UI backpressure
    // prevent process cleanup or restart.
    unawaited(session.logs.close());
    await Future.wait([
      for (final sub in session.output) _ignoreFailure(sub.cancel),
    ]);
    await _closeSink(session);
  }

  void dispose() {
    shutdown();
    if (!_statusController.isClosed) unawaited(_statusController.close());
  }
}

Future<void> _ignoreFailure(Future<void> Function() action) async {
  try {
    await action();
  } catch (_) {
    // Release the other resources even if one cleanup fails.
  }
}

final class _Session {
  final int id;
  final buffer = CircularLogBuffer();
  final logs = StreamController<String>.broadcast();
  final output = <StreamSubscription<String>>[];
  final started = Completer<bool>();
  final cancelled = Completer<void>();
  Completer<bool>? stopping;
  SupervisedProcess? process;
  SupervisorLogSink? sink;
  Future<void>? sinkClosing;
  Future<void>? releasing;
  bool published = false;
  bool exited = false;
  bool outputDrained = false;

  _Session(this.id);

  void cancel() {
    if (!cancelled.isCompleted) cancelled.complete();
  }

  void addLine(String line) {
    buffer.add(line);
    if (!logs.isClosed) logs.add(line);
  }
}
