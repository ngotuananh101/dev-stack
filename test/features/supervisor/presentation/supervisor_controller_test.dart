import 'dart:async';

import 'package:dev_stack/features/supervisor/domain/supervisor_process.dart';
import 'package:dev_stack/features/supervisor/domain/supervisor_status.dart';
import 'package:dev_stack/features/supervisor/presentation/providers/supervisor_dependencies.dart';
import 'package:dev_stack/features/supervisor/presentation/providers/supervisor_controller.dart';
import 'package:dev_stack/features/supervisor/domain/supervisor_program.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../supervisor_test_support.dart';

/// A stand-in process whose exit the test controls.
class _FakeProcess implements SupervisedProcess {
  @override
  final int pid;
  _FakeProcess(this.pid);
  @override
  Stream<List<int>> get stdout => const Stream.empty();
  @override
  Stream<List<int>> get stderr => const Stream.empty();
  @override
  Future<int> get exitCode => Completer<int>().future;
}

void main() {
  test(
    'seeds status from the manager for an already-running program (I4)',
    () async {
      addTearDown(() {});

      var nextPid = 500;
      final manager = fixtureSupervisor(
        spawner: (_) async => _FakeProcess(nextPid++),
        treeKiller: (_) async {},
        delay: (_) async {},
      );
      addTearDown(manager.stopAll);

      // The program is already running before the provider is ever read — as it
      // would be after an auto-start at launch.
      await manager.start(
        SupervisorProgram(id: 1, name: 'Queue', command: 'sleep 30'),
      );
      expect(manager.statusOf(1), SupervisorStatus.running);

      addTearDown(manager.dispose);
      final container = ProviderContainer.test(
        overrides: [supervisorManagerProvider.overrideWithValue(manager)],
      );
      addTearDown(container.dispose);

      // No status event is emitted after subscription; the map must still be
      // seeded with the running status.
      final statuses = container.read(supervisorStatusProvider);
      expect(statuses[1], SupervisorStatus.running);
    },
  );
}
