import 'dart:async';
import 'dart:convert';

import 'package:dev_stack/features/supervisor/application/supervisor_manager.dart';
import 'package:dev_stack/features/supervisor/domain/supervisor_process.dart';
import 'package:dev_stack/features/supervisor/domain/supervisor_program.dart';
import 'package:dev_stack/features/supervisor/domain/supervisor_status.dart';
import 'package:flutter_test/flutter_test.dart';

import '../supervisor_test_support.dart';

class _Child implements SupervisedProcess {
  @override
  final int pid;
  final exit = Completer<int>();
  int cancellations = 0;
  late final out = StreamController<List<int>>(onCancel: () => cancellations++);
  late final err = StreamController<List<int>>(onCancel: () => cancellations++);
  _Child(this.pid);
  @override
  Future<int> get exitCode => exit.future;
  @override
  Stream<List<int>> get stdout => out.stream;
  @override
  Stream<List<int>> get stderr => err.stream;
}

class _ClosingSink extends FixtureSupervisorSink {
  final closing = Completer<void>();
  final finish = Completer<void>();

  @override
  Future<void> close() async {
    closing.complete();
    await finish.future;
    await super.close();
  }
}

Future<void> _tick() => Future<void>.delayed(Duration.zero);

void main() {
  late FixtureSupervisorStore store;
  late SupervisorManager manager;
  late SupervisorProgram program;
  late List<_Child> children;
  late List<FixtureSupervisorSink> sinks;
  late List<String> commands;
  late List<String> failures;
  late List<int> killed;
  late Completer<void> backoff;
  late List<Duration> delays;
  late DateTime now;
  late String? fault;
  late FixtureSupervisorSink? firstSink;

  setUp(() {
    store = FixtureSupervisorStore();
    children = [];
    sinks = [];
    commands = [];
    failures = [];
    killed = [];
    fault = null;
    firstSink = null;
    backoff = Completer<void>();
    delays = [];
    now = DateTime.utc(2026, 12, 15);
    program = store.save(
      SupervisorProgram(
        id: 1,
        name: 'worker',
        command: 'first',
        restartDelaySeconds: 2,
        restartWindowSeconds: 10,
        maxRestarts: 1,
      ),
    );
    manager = SupervisorManager(
      store: store,
      spawner: (p) async {
        commands.add(p.command);
        if (fault == 'spawn') throw StateError('spawn failed');
        final child = _Child(101 + children.length);
        children.add(child);
        return child;
      },
      treeKiller: (pid) async => killed.add(pid),
      treeKillerSync: killed.add,
      directoryExists: (_) => fault != 'directory',
      openLog: (_) {
        if (fault == 'log') throw StateError('cannot open log');
        final sink =
            (sinks.isEmpty ? firstSink : null) ?? FixtureSupervisorSink();
        sinks.add(sink);
        return sink;
      },
      now: () => now,
      delay: (delay) {
        delays.add(delay);
        return backoff.future;
      },
      reportError: (message) async => failures.add(message),
    );
  });

  tearDown(() async {
    manager.dispose();
    for (final child in children) {
      unawaited(child.out.close());
      unawaited(child.err.close());
    }
    await _tick();
  });

  for (final change in ['disabled', 'deleted', 'no watchdog', 'new command']) {
    test('watchdog re-reads $change config after the wait', () async {
      await manager.start(program);
      children.single.exit.complete(1);
      await _tick();
      expect(manager.statusOf(1), SupervisorStatus.restarting);
      switch (change) {
        case 'disabled':
          program.enabled = false;
        case 'deleted':
          store.delete(1);
        case 'no watchdog':
          program.autoRestart = false;
        case 'new command':
          program.command = 'updated';
      }
      backoff.complete();
      await _tick();
      expect(commands, ['first', if (change == 'new command') 'updated']);
      expect(
        manager.statusOf(1),
        change == 'new command'
            ? SupervisorStatus.running
            : SupervisorStatus.stopped,
      );
    });
  }

  for (final change in ['disabled', 'deleted', 'no watchdog', 'new command']) {
    test('watchdog honors $change config saved during log cleanup', () async {
      final sink = _ClosingSink();
      firstSink = sink;
      await manager.start(program);
      children.single.exit.complete(1);
      await _tick();
      backoff.complete();
      await sink.closing.future;
      switch (change) {
        case 'disabled':
          store.save(
            SupervisorProgram(
              id: 1,
              name: 'worker',
              command: 'first',
              enabled: false,
            ),
          );
        case 'deleted':
          store.delete(1);
        case 'no watchdog':
          store.save(
            SupervisorProgram(
              id: 1,
              name: 'worker',
              command: 'first',
              autoRestart: false,
            ),
          );
        case 'new command':
          store.save(
            SupervisorProgram(id: 1, name: 'worker', command: 'updated'),
          );
      }
      sink.finish.complete();
      await _tick();
      expect(commands, ['first', if (change == 'new command') 'updated']);
      expect(
        manager.statusOf(1),
        change == 'new command'
            ? SupervisorStatus.running
            : SupervisorStatus.stopped,
      );
    });
  }

  for (final failure in ['spawn', 'directory', 'log']) {
    test(
      'watchdog $failure failure settles at fatal and reports diagnostics',
      () async {
        await manager.start(program);
        children.single.exit.complete(1);
        await _tick();
        program.workingDir = '/fixture';
        fault = failure;
        backoff.complete();
        await _tick();
        expect(manager.statusOf(1), SupervisorStatus.fatal);
        expect(manager.getPid(1), isNull);
        expect(failures.single, contains('worker'));
        expect(sinks.map((sink) => sink.closes), everyElement(1));
      },
    );
  }

  test('manual start resets retry budget after the cap is reached', () async {
    backoff.complete();
    await manager.start(program);
    children.last.exit.complete(1);
    await _tick();
    children.last.exit.complete(1);
    await _tick();
    expect(manager.statusOf(1), SupervisorStatus.fatal);
    expect(children, hasLength(2));
    await manager.start(program);
    children.last.exit.complete(1);
    await _tick();
    expect(children, hasLength(4));
    expect(manager.statusOf(1), SupervisorStatus.running);
  });

  test('five real backoff intervals cannot keep a crash loop alive', () async {
    program
      ..autoStart = true
      ..maxRestarts = 5
      ..restartWindowSeconds = 60;
    await manager.startAutoStart();
    for (final seconds in [2, 4, 8, 16, 32]) {
      children.last.exit.complete(1);
      await _tick();
      expect(manager.statusOf(1), SupervisorStatus.restarting);
      expect(delays.last, Duration(seconds: seconds));
      now = now.add(delays.last);
      backoff.complete();
      backoff = Completer<void>();
      await _tick();
      expect(manager.statusOf(1), SupervisorStatus.running);
    }

    // The sixth exit is 62 seconds after the first, all of it spent waiting.
    children.last.exit.complete(1);
    await _tick();
    expect(manager.statusOf(1), SupervisorStatus.fatal);
    expect(manager.getPid(1), isNull);
    expect(manager.getLogBuffer(1).last, contains('Exceeded max restarts'));
    expect(delays, hasLength(5));
    backoff.complete();
    await _tick();
    expect(children, hasLength(6));
  });

  test('clock releases the retry budget after its rolling window', () async {
    backoff.complete();
    await manager.start(program);
    children.last.exit.complete(1);
    await _tick();
    now = now.add(const Duration(seconds: 10, microseconds: 1));
    children.last.exit.complete(1);
    await _tick();
    expect(children, hasLength(3));
    expect(manager.statusOf(1), SupervisorStatus.running);
  });

  test(
    'retains bounded output and keeps lifecycle messages out of file logs',
    () async {
      program.maxRestarts = 0;
      await manager.start(program);
      final child = children.single;
      final lines = <String>[];
      final subscription = manager.getLogStream(1).listen(lines.add);
      addTearDown(subscription.cancel);
      child.out.add(
        utf8.encode([for (var i = 0; i < 1001; i++) 'line $i\n'].join()),
      );
      await _tick();
      child.err.add(utf8.encode('warning\n'));
      await _tick();
      expect(manager.getLogBuffer(1), hasLength(1000));
      expect(manager.getLogBuffer(1).first, 'line 2');
      expect(lines.last, '[ERROR] warning');
      expect(sinks.single.lines.last, (now, '[ERROR] warning'));
      await child.out.close();
      await child.err.close();
      child.exit.complete(1);
      await _tick();
      expect(manager.getLogBuffer(1).last, contains('Exceeded max restarts'));
      expect(lines, contains('[Process exited with code 1]'));
      expect(sinks.single.lines, hasLength(1002));
      expect(sinks.single.closes, 1);
      manager.clearLogs(1);
      expect(manager.getLogBuffer(1), isEmpty);
    },
  );

  for (final action in ['stop', 'replace', 'shutdown']) {
    test(
      '$action closes the old sink and pipes despite a paused log subscriber',
      () async {
        await manager.start(program);
        final child = children.single;
        final sink = sinks.single;
        final sub = manager.getLogStream(1).listen((_) {})..pause();
        addTearDown(sub.cancel);
        switch (action) {
          case 'stop':
            await manager.stop(1);
          case 'replace':
            await manager.restart(program);
          case 'shutdown':
            manager.shutdown();
        }
        await _tick();
        expect(killed, [101]);
        expect(child.cancellations, 2);
        expect(sink.closes, 1);
        expect(manager.getPid(1), action == 'replace' ? 102 : null);
      },
    );
  }

  test('blank command does not open a log or launch', () async {
    program.command = '  ';
    expect(await manager.start(program), isFalse);
    expect(commands, isEmpty);
    expect(sinks, isEmpty);
  });
}
