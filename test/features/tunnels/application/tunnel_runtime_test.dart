import 'dart:async';
import 'dart:convert';

import 'package:dev_stack/features/tunnels/application/tunnel_binaries.dart';
import 'package:dev_stack/features/tunnels/application/tunnel_process.dart';
import 'package:dev_stack/features/tunnels/application/tunnel_runtime.dart';
import 'package:dev_stack/features/tunnels/data/drivers/cloudflare_driver.dart';
import 'package:dev_stack/features/tunnels/data/drivers/ngrok_driver.dart';
import 'package:dev_stack/features/tunnels/domain/tunnel_model.dart';
import 'package:dev_stack/features/tunnels/domain/tunnel_session.dart';
import 'package:dev_stack/features/tunnels/domain/tunnel_store.dart';
import 'package:dev_stack/features/tunnels/domain/tunnel_update_result.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/tunnel_fakes.dart';

void main() {
  late _Store store;
  late _Binaries binaries;
  late FakeTunnelProcess child;
  late TunnelRuntime runtime;
  late List<String> lookups;
  late Map<String, String> defaults;
  late List<List<String>> launches;
  late TunnelSpawner spawn;
  final now = DateTime.utc(2026, 12, 15);
  const registered = 'INF Registered tunnel connection connIndex=0';
  const ingress =
      r'INF Updated to new configuration '
      r'config="{\"ingress\":[{\"hostname\":\"app.example.com\",\"service\":\"http://localhost:80\"}]}" version=3';

  TunnelModel tunnel({
    int id = 1,
    String provider = 'cloudflare',
    String? token,
    String? domain,
  }) => TunnelModel(
    id: id,
    name: 'Test tunnel',
    provider: provider,
    authToken: token,
    customDomain: domain,
  );

  Future<TunnelSession> emit(String line, {bool stderr = true}) async {
    final event = runtime.sessionsStream.firstWhere(
      (sessions) => sessions[1]?.logs.lastOrNull == line,
    );
    (stderr ? child.emitStderr : child.emitStdout)(utf8.encode('$line\n'));
    return (await event)[1]!;
  }

  setUp(() {
    store = _Store();
    binaries = _Binaries();
    child = FakeTunnelProcess(1234);
    lookups = [];
    defaults = {};
    launches = [];
    spawn = (_, _) async => child;
    runtime = TunnelRuntime(
      store: store,
      spawn: (executable, args) {
        launches.add(List.of(args));
        return spawn(executable, args);
      },
      binaries: binaries,
      drivers: {'cloudflare': CloudflareDriver(), 'ngrok': NgrokDriver()},
      defaultTokenFor: (provider) {
        lookups.add(provider);
        return defaults[provider];
      },
      now: () => now,
      logError: (_) {},
    );
    addTearDown(() async {
      await runtime.dispose();
      await child.finish(0);
    });
  });

  test('registers session and tracks state transitions', () async {
    await runtime.startTunnel(tunnel());
    final connecting = runtime.getSession(1)!;
    expect(connecting.status, TunnelStatus.connecting);
    expect(connecting.pid, 1234);
    expect(connecting.connectedAt, now);
    await runtime.stopTunnel(1);
    expect(runtime.getSession(1)?.status, TunnelStatus.stopped);
    expect(child.stopCount, 1);
  });

  test('transitions from connecting to running when Cloudflare emits public URL to stderr', () async {
    await runtime.startTunnel(tunnel());
    expect(runtime.getSession(1)?.status, TunnelStatus.connecting);
    expect(runtime.getSession(1)?.publicUrl, isNull);
    final running = await emit(
      'INF | https://purple-butterfly-123.trycloudflare.com |',
    );
    expect(running.status, TunnelStatus.running);
    expect(running.publicUrl, 'https://purple-butterfly-123.trycloudflare.com');
  });

  group('Cloudflare token tunnels', () {
    test('runs on the custom domain once a connection is registered', () async {
      await runtime.startTunnel(
        tunnel(token: 'fixture-token', domain: 'https://fallback.example.com/'),
      );
      final session = await emit(registered);
      expect(session.status, TunnelStatus.running);
      expect(session.publicUrl, 'https://fallback.example.com');
      expect((await emit(ingress)).publicUrl, 'https://app.example.com');
      expect((await emit(registered)).publicUrl, 'https://app.example.com');
    });

    test(
      'runs on the dashboard hostname when no custom domain is set',
      () async {
        await runtime.startTunnel(tunnel(token: 'fixture-token'));
        await emit(registered);
        final session = await emit(ingress);
        expect(session.status, TunnelStatus.running);
        expect(session.publicUrl, 'https://app.example.com');
      },
    );

    test(
      'runs without a URL when neither a domain nor a hostname is known',
      () async {
        await runtime.startTunnel(tunnel(token: 'fixture-token'));
        final session = await emit(registered);
        expect(session.status, TunnelStatus.running);
        expect(session.publicUrl, isNull);
      },
    );
  });

  test('transitions from connecting to running when ngrok emits JSON log to stdout', () async {
    await runtime.startTunnel(tunnel(provider: 'ngrok')..targetPort = 3000);
    expect(runtime.getSession(1)?.status, TunnelStatus.connecting);
    await emit(
      '{"lvl":"info","msg":"started tunnel","url":"https://abc.ngrok-free.app"}',
      stderr: false,
    );
    final session = await emit(
      '{"lvl":"info","msg":"starting web service","addr":"127.0.0.1:4040"}',
      stderr: false,
    );
    expect(session.status, TunnelStatus.running);
    expect(session.publicUrl, 'https://abc.ngrok-free.app');
    expect(session.webInspectorUrl, 'http://127.0.0.1:4040');
  });

  test('retains newest 500 lines across both streams', () async {
    await runtime.startTunnel(tunnel());
    for (var line = 1; line <= 501; line++) {
      await emit('line $line', stderr: line.isEven);
    }
    final session = runtime.getSession(1)!;
    expect(session.logs.length, 500);
    expect(session.logs.first, 'line 2');
    expect(session.logs.last, 'line 501');
  });

  test(
    'decodes split UTF-8 bytes without mutating published snapshots',
    () async {
      await runtime.startTunnel(tunnel());
      final before = runtime.currentSessions;
      final after = runtime.sessionsStream.firstWhere(
        (value) => value[1]!.logs.isNotEmpty,
      );
      final bytes = utf8.encode('café\n');
      child.emitStdout(bytes.sublist(0, 4));
      child.emitStdout(bytes.sublist(4));
      final snapshot = await after;
      expect(snapshot[1]!.logs, ['café']);
      expect(before[1]!.logs, isEmpty);
      expect(snapshot.clear, throwsUnsupportedError);
      expect(() => snapshot[1]!.logs.add('unowned'), throwsUnsupportedError);
    },
  );

  for (final code in [0, 7]) {
    test(
      'exit code $code retains history without keeping a live handle',
      () async {
        await runtime.startTunnel(tunnel());
        await emit('last line');
        final status = code == 0 ? TunnelStatus.stopped : TunnelStatus.error;
        final event = runtime.sessionsStream.firstWhere(
          (value) => value[1]?.status == status,
        );
        await child.finish(code);
        final session = (await event)[1]!;
        expect(session.logs, ['last line']);
        expect(
          session.errorMessage,
          code == 0 ? isNull : 'Process exited with code 7',
        );
        await runtime.dispose();
        expect(child.stopCount, 0);
      },
    );
  }

  test('rejects unsupported drivers before save or spawn', () async {
    await expectLater(
      runtime.startTunnel(tunnel(provider: 'unsupported')),
      throwsArgumentError,
    );
    expect(store.rows, isEmpty);
    expect(runtime.currentSessions, isEmpty);
    expect(launches, isEmpty);
  });

  test(
    'assigns the ID and timestamp before readiness without storing the default',
    () async {
      final readiness = Completer<bool>();
      binaries.readiness = readiness.future;
      defaults['cloudflare'] = 'fallback';
      final draft = tunnel(id: 0);
      final start = runtime.startTunnel(draft);
      expect(draft.id, 42);
      expect(store.rows[42]?.lastActiveAt, now);
      expect(store.rows[42]?.authToken, isNull);
      expect(runtime.getSession(42)?.status, TunnelStatus.downloadingBinary);
      readiness.complete(true);
      await start;
      expect(launches.single, ['tunnel', 'run', '--token', 'fallback']);
    },
  );

  test('explicit tokens take precedence without reading settings', () async {
    await runtime.startTunnel(
      tunnel(token: ' row-token '),
      defaultToken: 'default',
    );
    expect(launches.single, ['tunnel', 'run', '--token', 'row-token']);
    await runtime.stopTunnel(1);
    await runtime.startTunnel(tunnel(), defaultToken: 'explicit-default');
    expect(launches.last, ['tunnel', 'run', '--token', 'explicit-default']);
    expect(lookups, isEmpty);
  });

  test('reads fresh defaults for each provider and preserves non-null blank tokens', () async {
    defaults['ngrok'] = 'first';
    for (final token in [null, null, '', '  ']) {
      await runtime.startTunnel(tunnel(provider: 'ngrok', token: token));
      final args = launches.last;
      if (token == null) {
        expect(args[args.indexOf('--authtoken') + 1], defaults['ngrok']);
      } else {
        expect(args, isNot(contains('--authtoken')));
      }
      expect(store.rows[1]?.authToken, token);
      defaults['ngrok'] = 'next';
      await runtime.stopTunnel(1);
    }
    expect(lookups, List.filled(4, 'ngrok'));
  });

  test(
    'cancelling during binary download stops the tunnel instead of erroring',
    () async {
      binaries.readiness = Future.value(false);
      binaries.download = (_, cancellation) async {
        throw StateError(await cancellation!.whenCancelled);
      };
      final start = runtime.startTunnel(tunnel());
      await binaries.downloadStarted.future;
      expect(runtime.getSession(1)?.status, TunnelStatus.downloadingBinary);
      await runtime.cancelStart(1);
      await start;
      expect(runtime.getSession(1)?.status, TunnelStatus.stopped);
      expect(runtime.getSession(1)?.errorMessage, isNull);
      expect(launches, isEmpty);
    },
  );

  test('cancelStart is a no-op when the tunnel is not starting', () async {
    await runtime.cancelStart(1);
    expect(runtime.getSession(1), isNull);
  });

  test('duplicate start during readiness launches once', () async {
    final ready = Completer<bool>();
    binaries.readiness = ready.future;
    final first = runtime.startTunnel(tunnel());
    final duplicate = runtime.startTunnel(tunnel());
    ready.complete(true);
    await Future.wait([first, duplicate]);
    await runtime.startTunnel(tunnel());
    expect(launches.length, 1);
  });

  test('delete during download never recreates the row or session', () async {
    binaries.readiness = Future.value(false);
    final release = Completer<void>();
    binaries.download = (progress, _) async {
      await release.future;
      progress?.call(1);
    };
    final start = runtime.startTunnel(tunnel());
    await binaries.downloadStarted.future;
    await runtime.deleteTunnel(1);
    release.complete();
    await start;
    expect(store.rows, isEmpty);
    expect(runtime.getSession(1), isNull);
    expect(launches, isEmpty);
  });

  test('a late stop after delete does not recreate a session', () async {
    final stopGate = Completer<void>();
    final stopStarted = Completer<void>();
    addTearDown(() {
      if (!stopGate.isCompleted) stopGate.complete();
    });
    final process = _GatedStopProcess(
      stopGate: stopGate,
      stopStarted: stopStarted,
    );
    addTearDown(() => process.finish(0));
    spawn = (_, _) async => process;

    await runtime.startTunnel(tunnel());
    final deleted = runtime.deleteTunnel(1);
    await stopStarted.future;
    stopGate.complete();
    await deleted;

    expect(store.rows, isEmpty);
    expect(runtime.getSession(1), isNull);

    await runtime.stopTunnel(1);
    expect(runtime.getSession(1), isNull);
    expect(process.stopCount, 1);
  });

  for (final cancel in [true, false]) {
    test(
      cancel
          ? 'a cancel that lands while the launch is in flight stops the process'
          : 'stop during spawn reaps the late handle',
      () async {
        final entered = Completer<void>();
        final release = Completer<TunnelProcess>();
        spawn = (_, _) {
          entered.complete();
          return release.future;
        };
        final start = runtime.startTunnel(tunnel());
        await entered.future;
        await (cancel ? runtime.cancelStart(1) : runtime.stopTunnel(1));
        release.complete(child);
        await start;
        expect(child.stopCount, 1);
        expect(runtime.getSession(1)?.status, TunnelStatus.stopped);
        expect(runtime.getSession(1)?.pid, isNull);
      },
    );
  }

  test('dispose cancels launches that are still in flight', () async {
    binaries.readiness = Future.value(false);
    binaries.download = (_, cancellation) async {
      throw StateError(await cancellation!.whenCancelled);
    };
    final start = runtime.startTunnel(tunnel());
    await binaries.downloadStarted.future;
    await runtime.dispose();
    await start;
    expect(runtime.getSession(1), isNull);
    expect(launches, isEmpty);
  });

  test('dispose during PID resolution reaps the late handle', () async {
    final gated = _GatedPid();
    addTearDown(() => gated.finish(0));
    spawn = (_, _) async => gated;
    final done = runtime.sessionsStream.drain<void>();
    final start = runtime.startTunnel(tunnel());
    await gated.pidRequested.future;
    final disposed = runtime.dispose();
    gated.releasePid.complete(123);
    await Future.wait([disposed, start, done]);
    expect(gated.stopCount, 1);
    expect(runtime.currentSessions, isEmpty);
  });

  test('double update downloads once', () async {
    final gate = Completer<void>();
    addTearDown(() => gate.isCompleted ? null : gate.complete());
    binaries.download = (_, _) => gate.future;
    final first = runtime.updateBinary('cloudflare');
    await binaries.downloadStarted.future;
    expect(runtime.currentUpdates, {'cloudflare'});
    expect(() => runtime.currentUpdates.clear(), throwsUnsupportedError);
    expect(
      await runtime.updateBinary('CLOUDFLARE'),
      TunnelUpdateResult.alreadyUpdating,
    );
    expect(binaries.downloads, ['cloudflare']);
    gate.complete();
    expect(await first, TunnelUpdateResult.updated);
    expect(runtime.currentUpdates, isEmpty);
  });

  test('other provider remains available', () async {
    final gate = Completer<void>();
    addTearDown(() => gate.isCompleted ? null : gate.complete());
    binaries.download = (_, _) => binaries.downloads.last == 'cloudflare'
        ? gate.future
        : Future<void>.value();
    final first = runtime.updateBinary('cloudflare');
    await binaries.downloadStarted.future;
    expect(await runtime.updateBinary('ngrok'), TunnelUpdateResult.updated);
    expect(binaries.downloads, ['cloudflare', 'ngrok']);
    expect(runtime.currentUpdates, {'cloudflare'});
    gate.complete();
    await first;
  });

  for (final fails in [false, true]) {
    test(
      'start waits for its provider update (${fails ? 'failure' : 'success'})',
      () async {
        final gate = Completer<void>();
        addTearDown(() => gate.isCompleted ? null : gate.complete());
        binaries.download = (_, _) async {
          await gate.future;
          if (fails) throw StateError('Update failed');
        };
        final update = runtime.updateBinary('cloudflare');
        final result = expectLater(
          update,
          fails ? throwsStateError : completion(TunnelUpdateResult.updated),
        );
        await binaries.downloadStarted.future;
        final start = runtime.startTunnel(tunnel());
        final other = FakeTunnelProcess(4321);
        addTearDown(() => other.finish(0));
        spawn = (executable, _) async =>
            executable == 'fixture-ngrok' ? other : child;
        await runtime.startTunnel(tunnel(id: 2, provider: 'ngrok'));
        expect(binaries.checked, ['ngrok']);
        expect(launches, hasLength(1));
        expect(runtime.getSession(1)?.pid, isNull);
        gate.complete();
        await result;
        await start;
        expect(binaries.checked, ['ngrok', 'cloudflare']);
        expect(runtime.getSession(1)?.pid, 1234);
        expect(runtime.currentUpdates, isEmpty);
      },
    );
  }

  test(
    'cancellation while waiting for update never checks readiness or spawns',
    () async {
      final gate = Completer<void>();
      addTearDown(() => gate.isCompleted ? null : gate.complete());
      binaries.download = (_, _) => gate.future;
      final update = runtime.updateBinary('cloudflare');
      await binaries.downloadStarted.future;
      final start = runtime.startTunnel(tunnel());
      await runtime.cancelStart(1);
      await start.timeout(const Duration(seconds: 2));
      expect(runtime.currentUpdates, {'cloudflare'});
      gate.complete();
      await update;
      expect(binaries.checked, isEmpty);
      expect(launches, isEmpty);
    },
  );

  test('same-provider starts share binary readiness before spawning', () async {
    final gate = Completer<void>();
    addTearDown(() => gate.isCompleted ? null : gate.complete());
    binaries.readiness = Future.value(false);
    binaries.download = (_, _) async {
      await gate.future;
      binaries.readiness = Future.value(true);
    };
    final first = runtime.startTunnel(tunnel());
    await binaries.downloadStarted.future;
    final second = runtime.startTunnel(tunnel(id: 2));
    expect(binaries.checked, ['cloudflare']);
    gate.complete();
    await Future.wait([first, second]);
    expect(binaries.downloads, ['cloudflare']);
    expect(launches, hasLength(2));
  });

  test('manual update is busy until cancelled download cleanup ends', () async {
    final gate = Completer<void>();
    addTearDown(() => gate.isCompleted ? null : gate.complete());
    binaries.readiness = Future.value(false);
    binaries.download = (_, _) => gate.future;
    final start = runtime.startTunnel(tunnel());
    await binaries.downloadStarted.future;
    await runtime.cancelStart(1);
    expect(await runtime.updateBinary('cloudflare'), TunnelUpdateResult.busy);
    gate.complete();
    await start;
    expect(
      await runtime.updateBinary('cloudflare'),
      TunnelUpdateResult.updated,
    );
  });

  test('manual update stays busy while tunnel stop is pending', () async {
    final stopGate = Completer<void>();
    final stopStarted = Completer<void>();
    addTearDown(() {
      if (!stopGate.isCompleted) stopGate.complete();
    });
    final process = _GatedStopProcess(
      stopGate: stopGate,
      stopStarted: stopStarted,
    );
    addTearDown(() => process.finish(0));
    spawn = (_, _) async => process;

    await runtime.startTunnel(tunnel());
    expect(runtime.getSession(1)?.status, TunnelStatus.connecting);

    final stopped = runtime.stopTunnel(1);
    await stopStarted.future;

    expect(binaries.downloads, isEmpty);
    expect(await runtime.updateBinary('cloudflare'), TunnelUpdateResult.busy);
    expect(binaries.downloads, isEmpty);

    stopGate.complete();
    await stopped;

    expect(
      await runtime.updateBinary('cloudflare'),
      TunnelUpdateResult.updated,
    );
    expect(binaries.downloads, ['cloudflare']);
  });

  test('manual update stays busy while a cancelled spawn is reaped', () async {
    final entered = Completer<void>();
    final release = Completer<TunnelProcess>();
    spawn = (_, _) {
      entered.complete();
      return release.future;
    };

    final start = runtime.startTunnel(tunnel());
    await entered.future;
    await runtime.cancelStart(1);

    // Spawn has not resolved yet, so the stop claim is deferred until the
    // late handle arrives and is reaped.
    expect(await runtime.updateBinary('cloudflare'), TunnelUpdateResult.busy);
    expect(binaries.downloads, isEmpty);

    release.complete(child);
    await start;
    expect(child.stopCount, 1);

    expect(
      await runtime.updateBinary('cloudflare'),
      TunnelUpdateResult.updated,
    );
    expect(binaries.downloads, ['cloudflare']);
  });

  test(
    'late exit from a stopped attempt cannot detach its replacement',
    () async {
      final old = FakeTunnelProcess(123);
      addTearDown(() => old.finish(0));
      spawn = (_, _) async => launches.length == 1 ? old : child;

      await runtime.startTunnel(tunnel());
      await runtime.stopTunnel(1);
      await runtime.startTunnel(tunnel());

      await old.finish(7);
      await Future<void>.delayed(Duration.zero);

      expect(runtime.getSession(1)?.pid, 1234);
      expect((await emit('new')).logs.last, 'new');
      await runtime.stopTunnel(1);
      expect(old.stopCount, 1);
      expect(child.stopCount, 1);
    },
  );

  test('old exit and finally cannot detach a replacement', () async {
    final old = _GatedPid();
    addTearDown(() => old.finish(0));
    spawn = (_, _) async => launches.length == 1 ? old : child;
    final first = runtime.startTunnel(tunnel());
    await old.pidRequested.future;
    await runtime.cancelStart(1);
    await runtime.startTunnel(tunnel());
    old.releasePid.complete(123);
    await first;
    await old.finish(7);
    expect(runtime.getSession(1)?.pid, 1234);
    expect((await emit('new')).logs.last, 'new');
    await runtime.stopTunnel(1);
    expect(old.stopCount, 1);
    expect(child.stopCount, 1);
  });
}

class _Store implements TunnelStore {
  final Map<int, TunnelModel> rows = {};
  int _nextId = 42;

  @override
  Stream<List<TunnelModel>> watch() => Stream.value(rows.values.toList());

  @override
  List<TunnelModel> listAutoStart() =>
      rows.values.where((row) => row.autoStart).toList();

  @override
  void delete(int id) => rows.remove(id);

  @override
  TunnelModel save(TunnelModel tunnel) {
    final id = tunnel.id == 0 ? _nextId++ : tunnel.id;
    return rows[id] = TunnelModel(
      id: id,
      name: tunnel.name,
      provider: tunnel.provider,
      targetType: tunnel.targetType,
      targetSiteDomain: tunnel.targetSiteDomain,
      targetPort: tunnel.targetPort,
      authToken: tunnel.authToken,
      customDomain: tunnel.customDomain,
      autoStart: tunnel.autoStart,
      createdAt: tunnel.createdAt,
      lastActiveAt: tunnel.lastActiveAt,
    );
  }
}

class _Binaries implements TunnelBinaries {
  Future<bool> readiness = Future.value(true);
  final downloadStarted = Completer<void>();
  final checked = <String>[];
  final downloads = <String>[];
  Future<void> Function(
    void Function(double)? progress,
    TunnelCancellation? cancellation,
  )?
  download;

  @override
  String getBinaryPath(String provider) => 'fixture-$provider';

  @override
  Future<bool> isBinaryDownloaded(String provider) {
    checked.add(provider);
    return readiness;
  }

  @override
  Future<void> downloadBinary(
    String provider, {
    void Function(double)? onProgress,
    TunnelCancellation? cancellation,
  }) async {
    downloads.add(provider);
    if (!downloadStarted.isCompleted) downloadStarted.complete();
    await download?.call(onProgress, cancellation);
  }
}

class _GatedPid extends FakeTunnelProcess {
  _GatedPid() : super(123);
  final pidRequested = Completer<void>();
  final releasePid = Completer<int>();

  @override
  Future<int> get childPid {
    pidRequested.complete();
    return releasePid.future;
  }
}

class _GatedStopProcess extends FakeTunnelProcess {
  _GatedStopProcess({required this.stopGate, required this.stopStarted})
    : super(1234);

  final Completer<void> stopGate;
  final Completer<void> stopStarted;

  @override
  Future<void> stop() async {
    stopCount++;
    if (!stopStarted.isCompleted) stopStarted.complete();
    await stopGate.future;
  }
}
