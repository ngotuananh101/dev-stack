import 'dart:io';

import '../../../core/services/background_process.dart';
import '../domain/cron_job.dart';
import '../domain/cron_run.dart';

/// Maximum characters retained from a run's combined stdout + stderr. Keeps a
/// noisy command from filling RAM (spec: cron output is "stdout + stderr,
/// capped").
const int cronCommandMaxOutputChars = 8000;

/// The real runner: one shell command, output captured.
///
/// The command is executed by an explicit shell rather than via
/// `runInShell: true`: the latter treats the whole command string as a single
/// executable name, so `echo hi` would look for a program literally named
/// `echo hi` and exit 127. Wrapping in `sh -c` / `cmd.exe /c` mirrors how the
/// supervisor spawns and makes arguments work.
///
/// The output cap is applied while the command runs (see
/// [BackgroundProcess.runCapped]): collecting the whole stream first made a
/// chatty job allocate its entire output in RAM before the 8 KB cap applied.
Future<CronRunResult> runCronCommand(CronJob job) async {
  final workingDirectory = job.workingDir.isEmpty ? null : job.workingDir;
  final result = await BackgroundProcess.runCapped(
    Platform.isWindows ? 'cmd.exe' : '/bin/sh',
    [Platform.isWindows ? '/c' : '-c', job.command],
    maxChars: cronCommandMaxOutputChars,
    workingDirectory: workingDirectory,
  );
  final output = result.truncated
      ? '${result.output}\n…[output truncated]'
      : result.output;
  return CronRunResult(exitCode: result.exitCode, output: output);
}
