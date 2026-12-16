import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'log_service.dart';

/// Runs non-interactive child processes without creating console windows.
abstract final class BackgroundProcess {
  static const startMode = ProcessStartMode.detached;

  /// Test-only replacement for [run]. Null in production, so the real process
  /// path below stays the only one that executes. Lets certificate-flow tests
  /// pin results without spawning mkcert, openssl or a package manager.
  @visibleForTesting
  static Future<ProcessResult> Function(
    String executable,
    List<String> arguments,
  )?
  debugRun;

  /// Test-only replacement for [runElevated], with the same production default.
  @visibleForTesting
  static Future<ProcessResult> Function(
    String executable,
    List<String> arguments,
  )?
  debugRunElevated;

  /// Starts a long-running managed process without displaying a console.
  ///
  /// On Windows, Dart tracks the GUI-subsystem wscript host, which waits for
  /// the real child and returns its exit code. The real PID is written by the
  /// wrapper and used by [stopManaged].
  static Future<ManagedBackgroundProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
  }) async {
    if (!Platform.isWindows) {
      final process = await Process.start(
        executable,
        arguments,
        workingDirectory: workingDirectory,
        environment: environment,
        includeParentEnvironment: includeParentEnvironment,
      );
      return ManagedBackgroundProcess._(process, Future.value(process.pid));
    }

    final files = await _HiddenProcessFiles.create();
    final script = _buildManagedStartScript(
      executable,
      arguments,
      files,
      workingDirectory: workingDirectory,
      environment: environment,
    );
    await files.powerShell.writeAsString(script);
    await files.vbScript.writeAsString(
      _buildHiddenLauncher(files.powerShell.path),
    );

    final host = await Process.start('wscript.exe', [
      '//B',
      '//NoLogo',
      files.vbScript.path,
    ]);
    // The temp files are only needed to ferry the PID out of the hidden
    // process. Once we have the PID (or give up waiting for it) they can be
    // deleted immediately — keeping them around until the *host* exits leaks
    // the temp dir if the host is killed without its exitCode future ever
    // completing.
    int childPidValue;
    try {
      childPidValue = await _waitForPid(files.pid);
    } finally {
      await files.dispose();
    }
    final childPid = Future<int>.value(childPidValue);
    return ManagedBackgroundProcess._(host, childPid);
  }

  @visibleForTesting
  static ({String executable, List<String> arguments}) buildLinuxKillArgs(
    int pid,
  ) {
    return (executable: 'kill', arguments: ['-TERM', '--', '-$pid']);
  }

  /// Builds the argv that force-kills the whole process group.
  ///
  /// Used once the graceful [buildLinuxKillArgs] signal has gone unanswered:
  /// a server that ignores `SIGTERM` must not stay alive holding its port while
  /// the UI claims it stopped.
  @visibleForTesting
  static ({String executable, List<String> arguments}) buildLinuxForceKillArgs(
    int pid,
  ) {
    return (executable: 'kill', arguments: ['-KILL', '--', '-$pid']);
  }

  /// Builds the argv that asks a running php-fpm master to reload in place.
  ///
  /// Unlike [buildLinuxKillArgs], the PID is **not** negated. `SIGUSR2` must be
  /// delivered to the master process only: php-fpm workers reset `SIGUSR2` to
  /// `SIG_DFL` in `fpm_signals_init_child()`, so signalling the whole process
  /// group would terminate every worker instead of triggering a graceful
  /// reload. Upstream systemd uses `ExecReload=/bin/kill -USR2 $MAINPID`.
  static ({String executable, List<String> arguments}) buildLinuxReloadArgs(
    int pid,
  ) {
    return (executable: 'kill', arguments: ['-USR2', '--', '$pid']);
  }

  static Future<void> stopManaged(
    ManagedBackgroundProcess process, {
    bool? isWindows,
    Future<ProcessResult> Function(String, List<String>)? runProcess,
  }) async {
    final onWindows = isWindows ?? Platform.isWindows;
    if (!onWindows) {
      final pid = process.pid;
      final runner = runProcess ?? Process.run;
      final killCmd = buildLinuxKillArgs(pid);
      try {
        final res = await runner(killCmd.executable, killCmd.arguments);
        if (res.exitCode != 0) {
          process.kill(ProcessSignal.sigterm);
        }
      } catch (_) {
        process.kill(ProcessSignal.sigterm);
      }
      return;
    }

    final childPid = await process.childPid.timeout(
      const Duration(seconds: 3),
      onTimeout: () => process.pid,
    );
    await run('taskkill', ['/F', '/T', '/PID', '$childPid']);
  }

  /// Force-kills a managed process after [stopManaged]'s graceful signal was
  /// not answered in time.
  ///
  /// On POSIX this signals the process group with `SIGKILL` (the same group
  /// [buildLinuxKillArgs] targets), falling back to the process handle; on
  /// Windows it is the same `taskkill /F /T` as [stopManaged]. Failure is
  /// swallowed — a process that already exited makes every kill fail.
  static Future<void> forceStopManaged(
    ManagedBackgroundProcess process, {
    bool? isWindows,
    Future<ProcessResult> Function(String, List<String>)? runProcess,
  }) async {
    final onWindows = isWindows ?? Platform.isWindows;
    if (!onWindows) {
      final killCmd = buildLinuxForceKillArgs(process.pid);
      final runner = runProcess ?? Process.run;
      try {
        final res = await runner(killCmd.executable, killCmd.arguments);
        if (res.exitCode != 0) {
          process.kill(ProcessSignal.sigkill);
        }
      } catch (_) {
        process.kill(ProcessSignal.sigkill);
      }
      return;
    }

    final childPid = await process.childPid.timeout(
      const Duration(seconds: 3),
      onTimeout: () => process.pid,
    );
    await run('taskkill', ['/F', '/T', '/PID', '$childPid']);
  }

  /// Runs a short command to completion without displaying a console window.
  static Future<ProcessResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    Encoding? stdoutEncoding = systemEncoding,
    Encoding? stderrEncoding = systemEncoding,
  }) async {
    final override = debugRun;
    if (override != null) {
      return override(executable, arguments);
    }
    if (!Platform.isWindows) {
      return Process.run(
        executable,
        arguments,
        workingDirectory: workingDirectory,
        environment: environment,
        includeParentEnvironment: includeParentEnvironment,
        runInShell: runInShell,
        stdoutEncoding: stdoutEncoding,
        stderrEncoding: stderrEncoding,
      );
    }

    final files = await _HiddenProcessFiles.create();
    try {
      final script = _buildRunScript(
        executable,
        arguments,
        files,
        workingDirectory: workingDirectory,
        environment: environment,
      );
      await files.powerShell.writeAsString(script);
      await files.vbScript.writeAsString(
        _buildHiddenLauncher(files.powerShell.path),
      );

      final launcherResult = await Process.run('wscript.exe', [
        '//B',
        '//NoLogo',
        files.vbScript.path,
      ]);
      final exitCode = await files.readExitCode(launcherResult.exitCode);
      final stdoutBytes = await files.readBytes(files.stdout);
      final stderrBytes = await files.readBytes(files.stderr);

      return ProcessResult(
        launcherResult.pid,
        exitCode,
        _decode(stdoutBytes, stdoutEncoding),
        _decode(stderrBytes, stderrEncoding),
      );
    } finally {
      await files.dispose();
    }
  }

  /// Runs a command to completion, keeping at most [maxChars] of its combined
  /// output.
  ///
  /// The output is capped **while streaming** on POSIX instead of being
  /// collected by [run] and truncated afterwards: a command that prints
  /// hundreds of megabytes would otherwise build the entire string in RAM
  /// before the cap applied. Output past the cap is still drained, so the
  /// child is never blocked writing into a full pipe.
  ///
  /// Windows keeps the hidden-launcher path (which captures through temp
  /// files) and applies the cap to the result; the console must stay hidden
  /// there, which a raw [Process.start] cannot guarantee.
  static Future<({int exitCode, String output, bool truncated})> runCapped(
    String executable,
    List<String> arguments, {
    required int maxChars,
    String? workingDirectory,
    Encoding? stdoutEncoding,
  }) async {
    if (Platform.isWindows || maxChars <= 0) {
      final result = await run(
        executable,
        arguments,
        workingDirectory: workingDirectory,
        stdoutEncoding: stdoutEncoding,
      );
      final combined = '${result.stdout}${result.stderr}'.trim();
      final truncated = combined.length > maxChars;
      return (
        exitCode: result.exitCode,
        output: truncated ? combined.substring(0, maxChars) : combined,
        truncated: truncated,
      );
    }

    final process = await Process.start(
      executable,
      arguments,
      workingDirectory: workingDirectory,
    );
    final buffer = StringBuffer();
    var truncated = false;

    void collect(String chunk) {
      if (truncated) return;
      final remaining = maxChars - buffer.length;
      if (remaining <= 0) {
        truncated = true;
        return;
      }
      if (chunk.length <= remaining) {
        buffer.write(chunk);
      } else {
        buffer.write(chunk.substring(0, remaining));
        truncated = true;
      }
    }

    final encoder = stdoutEncoding ?? systemEncoding;
    final stdoutDone = process.stdout
        .transform(encoder.decoder)
        .listen(collect)
        .asFuture<void>();
    final stderrDone = process.stderr
        .transform(encoder.decoder)
        .listen(collect)
        .asFuture<void>();
    final exitCode = await process.exitCode;
    // Draining must finish before the caller reads the output; a stream error
    // here just means the pipe broke, which is not worth propagating.
    await Future.wait([
      stdoutDone,
      stderrDone,
    ]).catchError((_) => const <void>[]);

    return (
      exitCode: exitCode,
      output: buffer.toString().trim(),
      truncated: truncated,
    );
  }

  @visibleForTesting
  static ({String executable, List<String> arguments}) buildLinuxElevatedArgs(
    String executable,
    List<String> arguments,
  ) {
    return (executable: 'pkexec', arguments: [executable, ...arguments]);
  }

  /// Runs a command with elevation (UAC on Windows, pkexec on Linux).
  static Future<ProcessResult> runElevated(
    String executable,
    List<String> arguments, {
    bool? isLinux,
    void Function(String)? logInfo,
    Future<ProcessResult> Function(String, List<String>)? runProcess,
  }) async {
    final override = debugRunElevated;
    if (override != null) {
      return override(executable, arguments);
    }
    final onLinux = isLinux ?? Platform.isLinux;
    if (onLinux) {
      final elevated = buildLinuxElevatedArgs(executable, arguments);
      final logMsg = arguments.isEmpty
          ? 'Audit: executing elevated command with pkexec: $executable'
          : 'Audit: executing elevated command with pkexec: $executable ${arguments.join(" ")}';
      if (logInfo != null) {
        logInfo(logMsg);
      } else {
        AppLogger.info(logMsg);
      }

      final runner = runProcess ?? Process.run;
      return runner(elevated.executable, elevated.arguments);
    }

    if (!Platform.isWindows) return run(executable, arguments);

    final files = await _HiddenProcessFiles.create();
    try {
      final argumentString = _windowsCommandLine(arguments);
      final script =
          '''
\$ErrorActionPreference = 'Stop'
try {
  \$process = Start-Process -FilePath ${_powerShellLiteral(executable)} -ArgumentList ${_powerShellLiteral(argumentString)} -Verb RunAs -WindowStyle Hidden -Wait -PassThru
  [IO.File]::WriteAllText(${_powerShellLiteral(files.exitCode.path)}, [string]\$process.ExitCode)
} catch {
  [IO.File]::WriteAllText(${_powerShellLiteral(files.stderr.path)}, \$_.Exception.Message)
  [IO.File]::WriteAllText(${_powerShellLiteral(files.exitCode.path)}, '1')
}
''';
      await files.powerShell.writeAsString(script);
      await files.vbScript.writeAsString(
        _buildHiddenLauncher(files.powerShell.path),
      );

      final launcherResult = await Process.run('wscript.exe', [
        '//B',
        '//NoLogo',
        files.vbScript.path,
      ]);
      final exitCode = await files.readExitCode(launcherResult.exitCode);

      return ProcessResult(
        launcherResult.pid,
        exitCode,
        '',
        utf8.decode(await files.readBytes(files.stderr), allowMalformed: true),
      );
    } finally {
      await files.dispose();
    }
  }

  static Future<ProcessResult> runElevatedPowerShell(String script) {
    return runElevated('powershell', [
      '-NoLogo',
      '-NoProfile',
      '-NonInteractive',
      '-WindowStyle',
      'Hidden',
      '-EncodedCommand',
      _powerShellEncodedCommand(script),
    ]);
  }

  /// Writes string content to a destination file, falling back to elevated
  /// permissions (pkexec cp on Linux, PowerShell Copy-Item on Windows)
  /// if a direct write fails (e.g. system files like /etc/php.ini).
  static Future<bool> writeStringElevated(
    String filePath,
    String content, {
    bool? isLinux,
    bool skipDirectWrite = false,
    Future<ProcessResult> Function(String, List<String>)? runProcess,
  }) async {
    // 1. Try direct write first
    if (!skipDirectWrite) {
      try {
        final file = File(filePath);
        await file.writeAsString(content);
        return true;
      } catch (e) {
        AppLogger.info(
          'Direct write to $filePath failed, trying elevation... $e',
        );
      }
    }

    // 2. Elevate via temporary file
    Directory? tempDir;
    try {
      tempDir = await Directory.systemTemp.createTemp('ponta_write_');
      final tempFile = File(p.join(tempDir.path, 'temp_file'));
      await tempFile.writeAsString(content);

      final onLinux = isLinux ?? Platform.isLinux;
      if (onLinux) {
        final runner = runProcess ?? Process.run;
        try {
          final chmodResult = await runner('chmod', ['600', tempFile.path]);
          if (chmodResult.exitCode != 0) {
            AppLogger.warning(
              'chmod 600 returned code ${chmodResult.exitCode}: ${chmodResult.stderr}',
            );
          }
        } catch (e) {
          AppLogger.warning('Could not set permissions 0600 on temp file: $e');
        }

        final result = await runElevated(
          'cp',
          [tempFile.path, filePath],
          isLinux: true,
          runProcess: runner,
        );
        if (result.exitCode == 0) {
          return true;
        }
        AppLogger.error('Elevated write failed: ${result.stderr}');
        return false;
      } else {
        final escapedTemp = tempFile.path.replaceAll("'", "''");
        final escapedDest = filePath.replaceAll("'", "''");
        final result = await runElevatedPowerShell(
          "Copy-Item -LiteralPath '$escapedTemp' -Destination '$escapedDest' -Force",
        );
        if (result.exitCode == 0) {
          return true;
        }
        AppLogger.error('Elevated write failed: ${result.stderr}');
        return false;
      }
    } catch (e) {
      AppLogger.error('Elevation failed for $filePath: $e');
      return false;
    } finally {
      if (tempDir != null && tempDir.existsSync()) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    }
  }

  static String _buildManagedStartScript(
    String executable,
    List<String> arguments,
    _HiddenProcessFiles files, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) {
    final environmentSetup = _environmentSetup(environment);
    final workingDirectorySetup = workingDirectory == null
        ? ''
        : '\$info.WorkingDirectory = ${_powerShellLiteral(workingDirectory)}';

    return '''
\$ErrorActionPreference = 'Stop'
try {
  \$info = New-Object Diagnostics.ProcessStartInfo
  \$info.FileName = ${_powerShellLiteral(executable)}
  \$info.Arguments = ${_powerShellLiteral(_windowsCommandLine(arguments))}
  \$info.UseShellExecute = \$false
  \$info.CreateNoWindow = \$true
  $workingDirectorySetup
  $environmentSetup
  \$process = New-Object Diagnostics.Process
  \$process.StartInfo = \$info
  [void]\$process.Start()
  [IO.File]::WriteAllText(${_powerShellLiteral(files.pid.path)}, [string]\$process.Id)
  \$process.WaitForExit()
  exit \$process.ExitCode
} catch {
  [IO.File]::WriteAllText(${_powerShellLiteral(files.stderr.path)}, \$_.Exception.Message)
  exit 1
}
''';
  }

  static String _buildRunScript(
    String executable,
    List<String> arguments,
    _HiddenProcessFiles files, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) {
    final environmentSetup = _environmentSetup(environment);
    final workingDirectorySetup = workingDirectory == null
        ? ''
        : '\$info.WorkingDirectory = ${_powerShellLiteral(workingDirectory)}';

    return '''
\$ErrorActionPreference = 'Stop'
\$utf8 = New-Object Text.UTF8Encoding(\$false)
try {
  \$info = New-Object Diagnostics.ProcessStartInfo
  \$info.FileName = ${_powerShellLiteral(executable)}
  \$info.Arguments = ${_powerShellLiteral(_windowsCommandLine(arguments))}
  \$info.UseShellExecute = \$false
  \$info.CreateNoWindow = \$true
  \$info.RedirectStandardOutput = \$true
  \$info.RedirectStandardError = \$true
  $workingDirectorySetup
  $environmentSetup
  \$process = New-Object Diagnostics.Process
  \$process.StartInfo = \$info
  [void]\$process.Start()
  # Read both pipes concurrently. Reading stdout to completion before touching
  # stderr deadlocks as soon as the child fills the stderr pipe (it blocks on
  # write, never closes stdout, and the first ReadToEnd never returns).
  \$stdoutTask = \$process.StandardOutput.ReadToEndAsync()
  \$stderrTask = \$process.StandardError.ReadToEndAsync()
  \$process.WaitForExit()
  \$stdout = \$stdoutTask.Result
  \$stderr = \$stderrTask.Result
  [IO.File]::WriteAllText(${_powerShellLiteral(files.stdout.path)}, \$stdout, \$utf8)
  [IO.File]::WriteAllText(${_powerShellLiteral(files.stderr.path)}, \$stderr, \$utf8)
  [IO.File]::WriteAllText(${_powerShellLiteral(files.exitCode.path)}, [string]\$process.ExitCode)
} catch {
  [IO.File]::WriteAllText(${_powerShellLiteral(files.stderr.path)}, \$_.Exception.Message, \$utf8)
  [IO.File]::WriteAllText(${_powerShellLiteral(files.exitCode.path)}, '1')
}
''';
  }

  static String _environmentSetup(Map<String, String>? environment) {
    return environment?.entries
            .map(
              (entry) =>
                  "\$info.EnvironmentVariables[${_powerShellLiteral(entry.key)}] = ${_powerShellLiteral(entry.value)}",
            )
            .join('\n') ??
        '';
  }

  static Future<int> _waitForPid(File pidFile) async {
    for (var attempt = 0; attempt < 100; attempt++) {
      if (pidFile.existsSync()) {
        final value = int.tryParse((await pidFile.readAsString()).trim());
        if (value != null) return value;
      }
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    throw StateError('Background process did not publish its PID');
  }

  static String _buildHiddenLauncher(String scriptPath) {
    final command =
        'powershell.exe -NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "$scriptPath"';
    return 'Set shell = CreateObject("WScript.Shell")\r\n'
        'code = shell.Run("${command.replaceAll('"', '""')}", 0, True)\r\n'
        'WScript.Quit code\r\n';
  }

  static String _windowsCommandLine(List<String> arguments) {
    return arguments.map(_quoteWindowsArgument).join(' ');
  }

  static String _quoteWindowsArgument(String argument) {
    if (argument.isEmpty) return '""';
    if (!RegExp(r'[\s"]').hasMatch(argument)) return argument;

    final result = StringBuffer('"');
    var backslashes = 0;
    for (final codeUnit in argument.codeUnits) {
      if (codeUnit == 0x5c) {
        backslashes++;
      } else if (codeUnit == 0x22) {
        result.write('\\' * (backslashes * 2 + 1));
        result.write('"');
        backslashes = 0;
      } else {
        result.write('\\' * backslashes);
        result.writeCharCode(codeUnit);
        backslashes = 0;
      }
    }
    result.write('\\' * (backslashes * 2));
    result.write('"');
    return result.toString();
  }

  static dynamic _decode(List<int> bytes, Encoding? encoding) {
    return encoding == null ? bytes : encoding.decode(bytes);
  }

  static String _powerShellLiteral(String value) {
    return "'${value.replaceAll("'", "''")}'";
  }

  static String _powerShellEncodedCommand(String script) {
    final bytes = <int>[];
    for (final codeUnit in script.codeUnits) {
      bytes
        ..add(codeUnit & 0xff)
        ..add(codeUnit >> 8);
    }
    return base64Encode(bytes);
  }
}

final class ManagedBackgroundProcess {
  final Process _host;
  final Future<int> childPid;

  ManagedBackgroundProcess._(this._host, this.childPid);

  factory ManagedBackgroundProcess.wrap(Process process) {
    return ManagedBackgroundProcess._(process, Future.value(process.pid));
  }

  int get pid => _host.pid;
  Future<int> get exitCode => _host.exitCode;
  Stream<List<int>> get stdout => _host.stdout;
  Stream<List<int>> get stderr => _host.stderr;

  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    return _host.kill(signal);
  }
}

final class _HiddenProcessFiles {
  final Directory directory;
  final File powerShell;
  final File vbScript;
  final File stdout;
  final File stderr;
  final File exitCode;
  final File pid;

  _HiddenProcessFiles._(this.directory)
    : powerShell = File('${directory.path}\\run.ps1'),
      vbScript = File('${directory.path}\\run.vbs'),
      stdout = File('${directory.path}\\stdout.txt'),
      stderr = File('${directory.path}\\stderr.txt'),
      exitCode = File('${directory.path}\\exit.txt'),
      pid = File('${directory.path}\\pid.txt');

  static Future<_HiddenProcessFiles> create() async {
    final directory = await Directory.systemTemp.createTemp('ponta_process_');
    return _HiddenProcessFiles._(directory);
  }

  Future<List<int>> readBytes(File file) async {
    return file.existsSync() ? file.readAsBytes() : const [];
  }

  Future<int> readExitCode(int fallback) async {
    if (!exitCode.existsSync()) return fallback == 0 ? 1 : fallback;
    return int.tryParse((await exitCode.readAsString()).trim()) ?? 1;
  }

  Future<void> dispose() async {
    if (directory.existsSync()) {
      await directory.delete(recursive: true);
    }
  }
}
