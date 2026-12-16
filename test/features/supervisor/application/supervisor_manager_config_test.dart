import 'dart:async';
import 'dart:io';

import 'package:dev_stack/features/supervisor/domain/supervisor_process.dart';
import 'package:dev_stack/features/supervisor/domain/supervisor_program.dart';
import 'package:flutter_test/flutter_test.dart';

import '../supervisor_test_support.dart';

import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/features/supervisor/data/sqlite_supervisor_store.dart';

/// A controllable stand-in for a spawned process.
class _FakeProcess implements SupervisedProcess {
  @override
  final int pid;
  final _exit = Completer<int>();
  _FakeProcess(this.pid);

  @override
  Stream<List<int>> get stdout => const Stream.empty();
  @override
  Stream<List<int>> get stderr => const Stream.empty();
  @override
  Future<int> get exitCode => _exit.future;

  void exit(int code) {
    if (!_exit.isCompleted) _exit.complete(code);
  }
}

class _FakeSpawner {
  final List<_FakeProcess> spawned = [];
  int _nextPid = 100;

  Future<SupervisedProcess> spawn(SupervisorProgram program) async {
    final p = _FakeProcess(_nextPid++);
    spawned.add(p);
    return p;
  }
}

void main() {
  test('a program disabled during the backoff wait is not respawned', () async {
    final tempDir = Directory.systemTemp.createTempSync('sup_cfg_');
    addTearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    final db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
    addTearDown(db.close);

    final spawner = _FakeSpawner();
    final backoff = Completer<void>();
    final manager = fixtureSupervisor(
      store: SqliteSupervisorStore(db),
      spawner: spawner.spawn,
      treeKiller: (_) async {},
      // Hold the watchdog in its backoff until the test says so.
      delay: (_) => backoff.future,
    );
    addTearDown(() async {
      if (!backoff.isCompleted) backoff.complete();
      await manager.stopAll();
    });

    final program = SqliteSupervisorStore(db).save(
      SupervisorProgram(
        name: 'Queue',
        command: 'php artisan queue:work',
        workingDir: tempDir.path,
        autoRestart: true,
        maxRestarts: 5,
        restartWindowSeconds: 60,
        restartDelaySeconds: 30,
        enabled: true,
      ),
    );

    await manager.start(program);
    expect(spawner.spawned.length, 1);

    // The process crashes: the watchdog reads the config (enabled) and enters
    // the backoff wait.
    spawner.spawned.first.exit(1);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    // The user disables the program while the watchdog waits.
    final stored = SqliteSupervisorStore(db).get(program.id)!;
    stored.enabled = false;
    SqliteSupervisorStore(db).save(stored);

    backoff.complete();
    await Future<void>.delayed(const Duration(milliseconds: 50));

    // The watchdog must re-read the config: a program the user just disabled
    // must not be respawned with the stale snapshot.
    expect(
      spawner.spawned.length,
      1,
      reason: 'the disabled program must not be respawned',
    );
  });
}
