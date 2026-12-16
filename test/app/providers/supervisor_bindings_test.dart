import 'dart:async';

import 'package:dev_stack/app/providers/cron_bindings.dart';
import 'package:dev_stack/app/providers/desktop_bindings.dart';
import 'package:dev_stack/app/providers/supervisor_bindings.dart';
import 'package:dev_stack/app/providers/tunnels_bindings.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/features/supervisor/data/sqlite_supervisor_store.dart';
import 'package:dev_stack/features/supervisor/domain/supervisor_process.dart';
import 'package:dev_stack/features/supervisor/domain/supervisor_program.dart';
import 'package:dev_stack/features/supervisor/domain/supervisor_status.dart';
import 'package:dev_stack/features/supervisor/presentation/providers/supervisor_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../features/supervisor/supervisor_test_support.dart';
import '../../helpers/offline_app_ports.dart';

class _Process implements SupervisedProcess {
  @override
  final int pid;
  final _exit = Completer<int>();
  _Process(this.pid);

  @override
  Future<int> get exitCode => _exit.future;
  @override
  Stream<List<int>> get stdout => const Stream.empty();
  @override
  Stream<List<int>> get stderr => const Stream.empty();
}

void main() {
  late AppDatabase db;
  late SqliteSupervisorStore store;
  late ProviderContainer scope;
  late List<int> launches;
  late List<int> stopped;
  late List<int> killed;
  late List<FixtureSupervisorSink> sinks;
  late Completer<void> stopGate;

  setUp(() {
    db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
    addTearDown(db.close);
    store = SqliteSupervisorStore(db);
    launches = [];
    stopped = [];
    killed = [];
    sinks = [];
    stopGate = Completer<void>();
    scope = ProviderContainer.test(
      overrides: [
        ...offlineAppsOverrides(db: db, apps: const []),
        ...cronOverrides(),
        ...tunnelsOverrides(
          spawn: (_, _) async => throw StateError('Unexpected tunnel start'),
        ),
        ...supervisorOverrides(
          spawner: (program) async {
            launches.add(program.id);
            return _Process(100 + program.id);
          },
          treeKiller: (pid) async {
            stopped.add(pid);
            await stopGate.future;
          },
          treeKillerSync: killed.add,
          openLog: (_) {
            final sink = FixtureSupervisorSink();
            sinks.add(sink);
            return sink;
          },
        ),
      ],
    );
    addTearDown(scope.dispose);
  });

  test(
    'desktop autostart and UI share one runtime across subscriptions',
    () async {
      final worker = store.save(
        SupervisorProgram(name: 'auto', command: 'fixture', autoStart: true),
      );
      store.save(SupervisorProgram(name: 'manual', command: 'fixture'));
      store.save(
        SupervisorProgram(
          name: 'disabled',
          command: 'fixture',
          autoStart: true,
          enabled: false,
        ),
      );
      final desktop = scope.read(desktopBindingsProvider);
      await desktop.startAutoStartSupervisor();
      final controller = scope.read(supervisorControllerProvider);
      final first = scope.listen(supervisorStatusProvider, (_, _) {});
      expect(first.read()[worker.id], SupervisorStatus.running);
      expect(controller.getPid(worker.id), 100 + worker.id);
      first.close();
      await scope.pump();
      final second = scope.listen(supervisorStatusProvider, (_, _) {});
      expect(second.read()[worker.id], SupervisorStatus.running);
      expect(launches, [worker.id]);
      stopGate.complete();
      await desktop.stopSupervisor();
      await scope.pump();
      expect(second.read()[worker.id], SupervisorStatus.stopped);
      expect(stopped, [100 + worker.id]);
      expect(sinks.single.closes, 1);
    },
  );

  test(
    'synchronous desktop cleanup and scope disposal kill only once',
    () async {
      final program = store.save(
        SupervisorProgram(name: 'auto', command: 'fixture', autoStart: true),
      );
      final desktop = scope.read(desktopBindingsProvider);
      await desktop.startAutoStartSupervisor();
      desktop.stopSupervisorSync();
      expect(killed, [100 + program.id]);
      scope.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(killed, [100 + program.id]);
      expect(sinks.single.closes, 1);
    },
  );

  test('delete prevents a pending restart from launching an orphan', () async {
    final program = store.save(
      SupervisorProgram(name: 'worker', command: 'fixture'),
    );
    final controller = scope.read(supervisorControllerProvider);
    await controller.start(program);
    final restart = controller.restart(program);
    final deletion = controller.delete(program.id);
    stopGate.complete();
    await deletion;
    expect(await restart, isFalse);
    expect(launches, [program.id]);
    expect(store.get(program.id), isNull);
    expect(controller.getPid(program.id), isNull);
  });

  test(
    'save assigns ID and delete waits for stop before publishing removal',
    () async {
      final changes = scope.listen(supervisorProgramsProvider, (_, _) {});
      expect(await scope.read(supervisorProgramsProvider.future), isEmpty);
      final controller = scope.read(supervisorControllerProvider);
      final program = SupervisorProgram(name: 'worker', command: 'fixture');
      await controller.save(program);
      await scope.pump();
      expect(program.id, isPositive);
      expect(changes.read().requireValue.single.id, program.id);
      await controller.start(program);
      final deletion = controller.delete(program.id);
      await Future<void>.delayed(Duration.zero);
      expect(stopped, [100 + program.id]);
      expect(store.get(program.id), isNotNull);
      stopGate.complete();
      await deletion;
      await scope.pump();
      expect(changes.read().requireValue, isEmpty);
      expect(controller.getPid(program.id), isNull);
    },
  );
}
