import 'dart:async';
import 'dart:convert';

import '../domain/tunnel_driver.dart';
import '../domain/tunnel_model.dart';
import '../domain/tunnel_session.dart';
import '../domain/tunnel_store.dart';
import '../domain/tunnel_update_result.dart';
import 'tunnel_binaries.dart';
import 'tunnel_process.dart';

/// Owns the live attempt for each saved tunnel, independently of its viewers.
final class TunnelRuntime {
  TunnelRuntime({
    required this._store,
    required this._spawn,
    required this._binaries,
    required Map<String, TunnelDriver> drivers,
    required this._defaultTokenFor,
    required this._now,
    required this._logError,
  }) : _drivers = Map.unmodifiable(drivers);

  final TunnelStore _store;
  final TunnelSpawner _spawn;
  final TunnelBinaries _binaries;
  final Map<String, TunnelDriver> _drivers;
  final String? Function(String provider) _defaultTokenFor;
  final DateTime Function() _now;
  final void Function(String message) _logError;

  final _sessions = <int, TunnelSession>{};
  final _attempts = <int, _Attempt>{};
  final _stops = <int, Future<void>>{};
  final _stoppingProviders = <String, int>{};
  final _deleting = <int>{};
  final _binaryWork = <String, Completer<void>>{};
  final _updates = <String, _Cancellation>{};
  final _updateEvents = StreamController<Set<String>>.broadcast();
  final _events = StreamController<Map<int, TunnelSession>>.broadcast();
  bool _disposed = false;
  int _inFlightStarts = 0;
  Completer<void>? _startsIdle;
  Future<void>? _disposal;

  Map<int, TunnelSession> get currentSessions => Map.unmodifiable(_sessions);
  Stream<Map<int, TunnelSession>> get sessionsStream => _events.stream;
  Set<String> get currentUpdates => Set.unmodifiable(_updates.keys);
  Stream<Set<String>> get updatesStream => _updateEvents.stream;
  TunnelSession? getSession(int id) => _sessions[id];
  Stream<List<TunnelModel>> watchTunnels() => _store.watch();

  Future<TunnelModel> saveTunnel(TunnelModel tunnel) async => _save(tunnel);

  TunnelModel _save(TunnelModel tunnel) {
    final saved = _store.save(tunnel);
    tunnel.id = saved.id;
    return saved;
  }

  void _publish(int id, TunnelSession session) {
    if (_disposed) return;
    _sessions[id] = session;
    _events.add(currentSessions);
  }

  bool _owns(int id, _Attempt attempt) =>
      !_disposed && identical(_attempts[id], attempt);

  Future<void> startTunnel(TunnelModel tunnel, {String? defaultToken}) async {
    if (_disposed ||
        _attempts.containsKey(tunnel.id) ||
        _deleting.contains(tunnel.id)) {
      return;
    }
    final provider = tunnel.provider.toLowerCase();
    final driver = _drivers[provider];
    if (driver == null) {
      throw ArgumentError('Unsupported driver: ${tunnel.provider}');
    }
    final resolvedToken =
        defaultToken ??
        ((tunnel.authToken?.trim().isNotEmpty ?? false)
            ? null
            : _defaultTokenFor(provider));
    tunnel.lastActiveAt = _now();
    final saved = _save(tunnel);
    final id = saved.id;
    final attempt = _Attempt(provider);
    _attempts[id] = attempt;
    _inFlightStarts++;
    _publish(
      id,
      TunnelSession(tunnelId: id, status: TunnelStatus.downloadingBinary),
    );

    try {
      await _ensureBinary(id, attempt, saved.provider);
      if (!_owns(id, attempt)) return;
      attempt.downloading = false;
      final executable = _binaries.getBinaryPath(saved.provider);
      final args = driver.buildStartArguments(
        saved,
        defaultToken: resolvedToken,
      );
      _publish(
        id,
        TunnelSession(tunnelId: id, status: TunnelStatus.connecting),
      );
      final process = await _spawn(executable, args);
      attempt.process = process;
      if (!_owns(id, attempt)) {
        await _stopProcess(attempt, cancelled: true);
        return;
      }
      final pid = await process.childPid;
      if (!_owns(id, attempt)) {
        await _stopProcess(attempt, cancelled: true);
        return;
      }
      attempt.pid = pid;
      _publish(
        id,
        TunnelSession(
          tunnelId: id,
          status: TunnelStatus.connecting,
          pid: pid,
          connectedAt: _now(),
        ),
      );
      _observe(id, attempt, process, driver, saved.customDomain);
    } catch (error, stack) {
      await _stopProcess(attempt, cancelled: !_owns(id, attempt));
      if (!_owns(id, attempt)) return;
      _attempts.remove(id);
      _logError('Failed to start tunnel $id: $error\n$stack');
      _publish(
        id,
        TunnelSession(
          tunnelId: id,
          status: TunnelStatus.error,
          errorMessage: error.toString(),
        ),
      );
    } finally {
      if (attempt.stopDeferred) {
        attempt.stopDeferred = false;
        _releaseStoppingProvider(attempt.provider);
      }
      _inFlightStarts--;
      if (_inFlightStarts == 0) {
        _startsIdle?.complete();
        _startsIdle = null;
      }
    }
  }

  Future<TunnelUpdateResult> updateBinary(String provider) async {
    if (_disposed) throw StateError('Tunnel manager disposed');
    final key = provider.toLowerCase();
    if (_updates.containsKey(key)) return TunnelUpdateResult.alreadyUpdating;
    if (_binaryWork.containsKey(key) ||
        _stoppingProviders.containsKey(key) ||
        _attempts.values.any((attempt) => attempt.provider == key)) {
      return TunnelUpdateResult.busy;
    }

    final work = _binaryWork[key] = Completer<void>();
    final cancellation = _updates[key] = _Cancellation();
    _updateEvents.add(currentUpdates);
    try {
      // Manual updates always download, even with an installed binary.
      await _binaries.downloadBinary(provider, cancellation: cancellation);
      return TunnelUpdateResult.updated;
    } finally {
      _updates.remove(key);
      if (!_disposed) _updateEvents.add(currentUpdates);
      _finishBinaryWork(key, work);
    }
  }

  Future<void> _ensureBinary(int id, _Attempt attempt, String provider) async {
    final key = attempt.provider;
    while (_owns(id, attempt)) {
      final pending = _binaryWork[key];
      if (pending != null) {
        await Future.any<void>([
          pending.future,
          attempt.cancellation.whenCancelled.then<void>((_) {}),
        ]);
        continue;
      }
      final work = _binaryWork[key] = Completer<void>();
      try {
        final ready = await _binaries.isBinaryDownloaded(provider);
        if (!_owns(id, attempt) || ready) return;
        await _binaries.downloadBinary(
          provider,
          cancellation: attempt.cancellation,
          onProgress: (progress) {
            if (!_owns(id, attempt) || !attempt.downloading) return;
            _publish(id, _sessions[id]!.copyWith(downloadProgress: progress));
          },
        );
      } finally {
        _finishBinaryWork(key, work);
      }
      return;
    }
  }

  // This barrier only signals release. Each operation reports its own error,
  // and a waiting start rechecks the installed binary after a failed update.
  void _finishBinaryWork(String key, Completer<void> work) {
    _binaryWork.remove(key);
    work.complete();
  }

  void _retainStoppingProvider(String provider) {
    _stoppingProviders[provider] = (_stoppingProviders[provider] ?? 0) + 1;
  }

  void _releaseStoppingProvider(String provider) {
    final count = (_stoppingProviders[provider] ?? 0) - 1;
    if (count <= 0) {
      _stoppingProviders.remove(provider);
    } else {
      _stoppingProviders[provider] = count;
    }
  }

  void _observe(
    int id,
    _Attempt attempt,
    TunnelProcess process,
    TunnelDriver driver,
    String? customDomain,
  ) {
    void handleLine(String line) {
      if (!_owns(id, attempt)) return;
      final current = _sessions[id]!;
      final lines = [...current.logs, line];
      var next = current.copyWith(
        logs: List.unmodifiable(lines.skip(lines.length > 500 ? 1 : 0)),
      );
      final publicUrl = driver.parsePublicUrl(line, customDomain: customDomain);
      if (publicUrl != null) {
        next = next.copyWith(
          status: TunnelStatus.running,
          publicUrl: publicUrl,
        );
      }
      if (driver.isConnectionEstablished(line)) {
        next = next.copyWith(
          status: TunnelStatus.running,
          publicUrl: next.publicUrl ?? customDomainUrl(customDomain),
        );
      }
      final inspectorUrl = driver.parseInspectorUrl(line);
      if (inspectorUrl != null) {
        next = next.copyWith(webInspectorUrl: inspectorUrl);
      }
      _publish(id, next);
    }

    for (final output in [process.stdout, process.stderr]) {
      attempt.logs.add(
        output
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .listen(handleLine),
      );
    }
    unawaited(
      process.exitCode.then<void>(
        (code) => _onExit(id, attempt, code),
        onError: (Object _) => _onExit(id, attempt, 0),
      ),
    );
  }

  void _onExit(int id, _Attempt attempt, int code) {
    if (!_owns(id, attempt)) return;
    _attempts.remove(id);
    attempt.process = null;
    attempt.cancelLogs();
    _publish(
      id,
      _sessions[id]!.copyWith(
        status: code == 0 ? TunnelStatus.stopped : TunnelStatus.error,
        errorMessage: code == 0 ? null : 'Process exited with code $code',
      ),
    );
  }

  Future<void>? _stopProcess(
    _Attempt attempt, {
    required bool cancelled,
    bool quiet = false,
  }) {
    attempt.cancelLogs();
    final process = attempt.process;
    if (process == null) return attempt.stopping;
    attempt.process = null;
    return attempt.stopping = _reap(
      process,
      attempt.pid,
      cancelled: cancelled,
      quiet: quiet,
    );
  }

  Future<void> _reap(
    TunnelProcess process,
    int? pid, {
    required bool cancelled,
    required bool quiet,
  }) async {
    try {
      await process.stop();
    } catch (error) {
      if (!quiet) {
        final subject = cancelled
            ? 'cancelled tunnel process'
            : 'tunnel process';
        _logError(
          'Error stopping $subject ${pid ?? '(PID unavailable)'}: $error',
        );
      }
    }
  }

  Future<void> stopTunnel(int id) => _stop(id, onlyIfPresent: false);
  Future<void> cancelStart(int id) => _stop(id, onlyIfPresent: true);

  Future<void> _stop(int id, {required bool onlyIfPresent}) async {
    if (_disposed) return;
    final attempt = _attempts.remove(id);
    if (attempt == null) {
      await _stops[id];
      if (_disposed || _attempts.containsKey(id)) return;
      if (!onlyIfPresent && _sessions.containsKey(id)) {
        _publish(id, TunnelSession(tunnelId: id));
      }
      return;
    }

    final before = _sessions[id];
    attempt.cancellation.cancel('Tunnel start cancelled by user');
    _retainStoppingProvider(attempt.provider);
    try {
      final stopping = _stopProcess(attempt, cancelled: attempt.pid == null);
      if (stopping != null) {
        _stops[id] = stopping;
        await stopping;
        if (identical(_stops[id], stopping)) _stops.remove(id);
      } else {
        // Spawn or PID resolution is still pending. The detached start
        // releases this stop claim after it reaps the late process handle.
        attempt.stopDeferred = true;
      }
      if (identical(_sessions[id], before)) {
        _publish(id, TunnelSession(tunnelId: id));
      }
    } finally {
      if (!attempt.stopDeferred) {
        _releaseStoppingProvider(attempt.provider);
      }
    }
  }

  Future<void> deleteTunnel(int id) async {
    if (_disposed || !_deleting.add(id)) return;
    try {
      await stopTunnel(id);
      _store.delete(id);
      _sessions.remove(id);
      if (!_disposed) _events.add(currentSessions);
    } finally {
      _deleting.remove(id);
    }
  }

  void startAutoStart() {
    if (_disposed) return;
    for (final tunnel in _store.listAutoStart()) {
      unawaited(startTunnel(tunnel));
    }
  }

  Future<void> dispose() => _disposal ??= _dispose();

  Future<void> _dispose() async {
    _disposed = true;
    for (final cancellation in _updates.values) {
      cancellation.cancel('Tunnel manager disposed');
    }
    final attempts = _attempts.values.toList();
    _attempts.clear();
    for (final attempt in attempts) {
      attempt.cancellation.cancel('Tunnel manager disposed');
      attempt.cancelLogs();
    }
    if (_inFlightStarts > 0) {
      _startsIdle = Completer<void>();
      await _startsIdle!.future.timeout(
        const Duration(seconds: 10),
        onTimeout: () {},
      );
    }
    for (final attempt in attempts) {
      final stopping = _stopProcess(
        attempt,
        cancelled: attempt.pid == null,
        quiet: attempt.pid != null,
      );
      if (stopping != null) await stopping;
    }
    _sessions.clear();
    await Future.wait([_events.close(), _updateEvents.close()]);
  }
}

final class _Attempt {
  _Attempt(this.provider);

  final String provider;
  final cancellation = _Cancellation();
  final logs = <StreamSubscription<String>>[];
  bool downloading = true;
  bool stopDeferred = false;
  TunnelProcess? process;
  int? pid;
  Future<void>? stopping;

  void cancelLogs() {
    for (final subscription in logs) {
      unawaited(subscription.cancel());
    }
    logs.clear();
  }
}

final class _Cancellation implements TunnelCancellation {
  final _cancelled = Completer<String>();

  @override
  bool get isCancelled => _cancelled.isCompleted;

  @override
  Future<String> get whenCancelled => _cancelled.future;

  @override
  void cancel([String reason = 'cancelled']) {
    if (!isCancelled) _cancelled.complete(reason);
  }
}
