import 'dart:io';

import 'package:dev_stack/features/cron/data/cron_command_runner.dart';
import 'package:dev_stack/features/cron/domain/cron_job.dart';
import 'package:flutter_test/flutter_test.dart';

/// Simple output/exit-code, truncation marker and cap checks for the real
/// shell adapter. Each command is a short-lived child process; no service or
/// host resource is touched.
void main() {
  CronJob job(String command, {int id = 7, String workingDir = ''}) => CronJob(
    id: id,
    name: 'job$id',
    schedule: '* * * * *',
    command: command,
    workingDir: workingDir,
  );

  test('runs a command with arguments through a shell', () async {
    // Before the fix the runner passed the whole command as the executable
    // with `runInShell: true`, so `echo cron-ok` was looked up as a program
    // literally named "echo cron-ok" and exited 127.
    final result = await runCronCommand(job('echo cron-ok'));

    expect(result.exitCode, 0);
    expect(result.output, contains('cron-ok'));
  });

  test('reports the exit code of a failing command', () async {
    final result = await runCronCommand(
      job(Platform.isWindows ? 'exit /b 3' : 'exit 3', id: 8),
    );

    expect(result.exitCode, 3);
  });

  test('runs in the job working directory when one is set', () async {
    final dir = await Directory.systemTemp.createTemp('cron-runner-');
    addTearDown(() => dir.delete(recursive: true));

    final result = await runCronCommand(
      job(Platform.isWindows ? 'cd' : 'pwd', id: 9, workingDir: dir.path),
    );

    expect(result.exitCode, 0);
    expect(result.output.trim(), dir.path);
  });

  test('caps combined output with a truncation marker', () async {
    // Emit far more than the cap (POSIX only; Windows has no `head`).
    final result = await runCronCommand(
      job(
        Platform.isWindows
            ? 'for /L %i in (1,1,5000) do @echo 0123456789'
            : 'yes 0123456789 | head -n 5000',
        id: 10,
      ),
    );

    expect(result.exitCode, 0);
    expect(
      result.output.length,
      lessThanOrEqualTo(cronCommandMaxOutputChars + 32),
    );
    expect(result.output, endsWith('[output truncated]'));
  });

  test('output under the cap has no truncation marker', () async {
    final result = await runCronCommand(job('echo short', id: 11));

    expect(result.output, isNot(contains('[output truncated]')));
  });
}
