import 'package:dev_stack/features/supervisor/data/supervisor_process_adapter.dart';
import 'package:dev_stack/features/supervisor/domain/supervisor_process.dart';
import 'package:dev_stack/features/supervisor/domain/supervisor_program.dart';
import 'package:flutter_test/flutter_test.dart';

class _Process implements SupervisedProcess {
  @override
  int get pid => 101;
  @override
  Stream<List<int>> get stdout => const Stream.empty();
  @override
  Stream<List<int>> get stderr => const Stream.empty();
  @override
  Future<int> get exitCode async => 0;
}

void main() {
  for (final windows in [true, false]) {
    test(
      '${windows ? 'Windows' : 'POSIX'} launch keeps command and environment',
      () async {
        final calls = <(String, List<String>, String?, Map<String, String>?)>[];
        final adapter = SupervisorProcessAdapter(
          isWindows: () => windows,
          environment: (extra) => {'BASE': 'fixture', ...extra},
          launch:
              (executable, arguments, {workingDirectory, environment}) async {
                calls.add((
                  executable,
                  arguments,
                  workingDirectory,
                  environment,
                ));
                if (executable == 'setsid') {
                  throw StateError('setsid unavailable');
                }
                return _Process();
              },
        );
        final process = await adapter.spawn(
          SupervisorProgram(
            name: 'worker',
            command: 'fixture command',
            workingDir: windows ? '' : '/fixture',
            environmentJson: '{"WORKER":"test"}',
          ),
        );
        final expected =
            <(String, List<String>, String?, Map<String, String>?)>[
              if (windows)
                (
                  'cmd.exe',
                  ['/c', 'fixture command'],
                  null,
                  {'BASE': 'fixture', 'WORKER': 'test'},
                )
              else ...[
                (
                  'setsid',
                  ['/bin/sh', '-c', 'fixture command'],
                  '/fixture',
                  {'BASE': 'fixture', 'WORKER': 'test'},
                ),
                (
                  '/bin/sh',
                  ['-c', 'fixture command'],
                  '/fixture',
                  {'BASE': 'fixture', 'WORKER': 'test'},
                ),
              ],
            ];
        expect(process.pid, 101);
        expect(calls.length, expected.length);
        // Record equality is shallow for nested collections.
        for (var i = 0; i < calls.length; i++) {
          final (exe, args, dir, env) = calls[i];
          final (wantExe, wantArgs, wantDir, wantEnv) = expected[i];
          expect([exe, args, dir, env], [wantExe, wantArgs, wantDir, wantEnv]);
        }
      },
    );
  }
}
