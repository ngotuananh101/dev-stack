import 'dart:async';

import 'package:dev_stack/features/supervisor/application/supervisor_manager.dart';
import 'package:dev_stack/features/supervisor/domain/supervisor_process.dart';
import 'package:dev_stack/features/supervisor/domain/supervisor_status.dart';
import 'package:dev_stack/features/supervisor/domain/supervisor_program.dart';
import 'package:flutter_test/flutter_test.dart';

import '../supervisor_test_support.dart';

class _Process implements SupervisedProcess {
  @override
  final int pid;
  final exit = Completer<int>();
  final output = StreamController<List<int>>();
  final errors = StreamController<List<int>>();
  _Process(this.pid);

  @override
  Future<int> get exitCode => exit.future;
  @override
  Stream<List<int>> get stdout => output.stream;
  @override
  Stream<List<int>> get stderr => errors.stream;
}

void main() {
  late SupervisorManager manager;
  late List<int> graceful;
  late List<int> immediate;
  late SupervisorProgram program;
  late List<_Process> children;
  late Completer<SupervisedProcess> pending;
  late int launches;
  late Completer<void> backoff;
  late Completer<void> killGate;

  setUp(() async {
    graceful = [];
    immediate = [];
    children = [_Process(101), _Process(102)];
    pending = Completer<SupervisedProcess>();
    backoff = Completer<void>();
    killGate = Completer<void>();
    launches = 0;
    program = SupervisorProgram(id: 1, name: 'worker', command: 'fixture');
    final store = FixtureSupervisorStore()..save(program);
    manager = fixtureSupervisor(
      store: store,

      spawner: (_) =>
          launches++ == 0 ? pending.future : Future.value(children[1]),
      treeKiller: (pid) async {
        graceful.add(pid);
        await killGate.future;
      },
      treeKillerSync: immediate.add,
      delay: (_) => backoff.future,
    );
  });

  tearDown(() async {
    if (!killGate.isCompleted) killGate.complete();
    if (!backoff.isCompleted) backoff.complete();
    await manager.stopAll();
    manager.dispose();
    for (final child in children) {
      unawaited(child.output.close());
      unawaited(child.errors.close());
    }
  });

  test('duplicate starts share one pending launch', () async {
    final first = manager.start(program);
    final second = manager.start(program);
    pending.complete(children.first);
    expect(await Future.wait([first, second]), [true, true]);
    expect(launches, 1);
    expect(manager.getPid(1), 101);
  });

  test('graceful stop cleans up a child returned by pending spawn', () async {
    final start = manager.start(program);
    final stop = manager.stop(1);
    pending.complete(children.first);
    killGate.complete();
    expect(await start, isFalse);
    expect(await stop, isTrue);
    expect(graceful, [101]);
    expect(manager.getPid(1), isNull);
    expect(manager.statusOf(1), SupervisorStatus.stopped);
  });

  test(
    'final shutdown kills a late spawn without publishing its PID',
    () async {
      final start = manager.start(program);
      manager.shutdown();
      pending.complete(children.first);
      expect(await start, isFalse);
      expect(immediate, [101]);
      expect(manager.getPid(1), isNull);
      expect(manager.statusOf(1), SupervisorStatus.stopped);
      expect(await manager.start(program), isFalse);
      expect(launches, 1);
    },
  );

  test('restart joins a pending stop and ignores the old exit', () async {
    pending.complete(children.first);
    await manager.start(program);
    final stop = manager.stop(1);
    final restart = manager.restart(program);
    expect(launches, 1);
    killGate.complete();
    await stop;
    expect(await restart, isTrue);
    children.first.exit.complete(1);
    await Future<void>.delayed(Duration.zero);
    expect(graceful, [101]);
    expect(manager.getPid(1), 102);
    expect(manager.statusOf(1), SupervisorStatus.running);
  });

  test(
    'stop cancels a watchdog wait without signalling an exited PID',
    () async {
      pending.complete(children.first);
      await manager.start(program);
      children.first.exit.complete(1);
      await Future<void>.delayed(Duration.zero);
      expect(manager.statusOf(1), SupervisorStatus.restarting);
      killGate.complete();
      await manager.stop(1);
      backoff.complete();
      await Future<void>.delayed(Duration.zero);
      expect(graceful, isEmpty);
      expect(launches, 1);
      expect(manager.statusOf(1), SupervisorStatus.stopped);
    },
  );
}
