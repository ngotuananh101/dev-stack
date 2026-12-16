import 'dart:io';

import 'package:dev_stack/core/services/background_process.dart';
import 'package:dev_stack/features/tunnels/data/tunnel_process_adapter.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/tunnel_fakes.dart';

void main() {
  test('spawns through the normal process mode and wraps the exact handle', () async {
    final host = FakeDartTunnelProcess(pid: 4242);
    final calls = <({String executable, List<String> arguments, ProcessStartMode mode})>[];
    final stopped = <ManagedBackgroundProcess>[];
    final adapter = TunnelProcessAdapter(
      startHost: (executable, arguments, {mode = ProcessStartMode.normal}) async {
        calls.add((executable: executable, arguments: arguments, mode: mode));
        return host;
      },
      stopManaged: (process) async => stopped.add(process),
    );

    final process = await adapter.start('cloudflared', const ['tunnel', 'run']);

    expect(calls.single.executable, 'cloudflared');
    expect(calls.single.arguments, ['tunnel', 'run']);
    expect(calls.single.mode, ProcessStartMode.normal);
    expect(await process.childPid, 4242);

    final stdout = <List<int>>[];
    final stderr = <List<int>>[];
    final stdoutSub = process.stdout.listen(stdout.add);
    final stderrSub = process.stderr.listen(stderr.add);
    host.emitStdout([1, 2]);
    host.emitStderr([3]);
    await pumpEventQueue();
    expect(stdout, [
      [1, 2],
    ]);
    expect(stderr, [
      [3],
    ]);

    await process.stop();
    expect(stopped, hasLength(1));
    expect(stopped.single.pid, 4242);

    await host.finish(7);
    expect(await process.exitCode, 7);
    await stdoutSub.cancel();
    await stderrSub.cancel();
  });
}
