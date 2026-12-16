import 'dart:io';

import 'package:path/path.dart' as p;

import '../domain/site_model.dart';
import '../domain/site_runtime.dart';
import 'cli_process_manager.dart';
import 'site_paths.dart';

/// Starts one process for a terminal candidate. Injected so tests can record
/// argv without spawning anything.
typedef TerminalStarter =
    Future<void> Function(String executable, List<String> arguments, String workingDirectory);

/// Starts one non-Linux terminal process with the launcher's shell flag.
typedef PlatformTerminalStarter =
    Future<void> Function(
      String executable,
      List<String> arguments,
      String workingDirectory, {
      required bool runInShell,
    });

/// Runs a detached platform opener (the log file) without waiting.
typedef OpenerRunner = void Function(String executable, List<String> arguments);

/// Adapts the one [CliProcessManager] plus the platform launchers to the
/// Sites-owned runtime contract.
///
/// The manager reference is the same root instance composition binds, so this
/// adapter never owns process state. The log-file and terminal launchers carry
/// the exact argv, working directory, fallback order and error behavior the
/// widgets used before, now behind `dart:io` so presentation can stay free of
/// it. The PHP directory is resolved through [phpDirFor], supplied by
/// composition from the Apps catalog; the adapter never imports Apps.
final class SiteRuntimeAdapter implements SiteRuntime {
  SiteRuntimeAdapter({
    required this.manager,
    required this.phpDirFor,
    TerminalStarter? startLinuxTerminal,
    PlatformTerminalStarter? startPlatformTerminal,
    OpenerRunner? runOpener,
  }) : _startLinuxTerminal = startLinuxTerminal ?? _defaultLinuxStart,
       _startPlatformTerminal =
           startPlatformTerminal ?? _defaultPlatformStart,
       _runOpener = runOpener ?? _defaultRunOpener;

  final CliProcessManager manager;

  /// Resolves the PHP bin directory for the site's selected version, if any.
  final String? Function(SiteModel site) phpDirFor;

  final TerminalStarter _startLinuxTerminal;
  final PlatformTerminalStarter _startPlatformTerminal;
  final OpenerRunner _runOpener;

  static Future<void> _defaultLinuxStart(
    String executable,
    List<String> arguments,
    String workingDirectory,
  ) async {
    await Process.start(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      mode: ProcessStartMode.detached,
    );
  }

  static Future<void> _defaultPlatformStart(
    String executable,
    List<String> arguments,
    String workingDirectory, {
    required bool runInShell,
  }) async {
    await Process.start(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      runInShell: runInShell,
    );
  }

  static void _defaultRunOpener(String executable, List<String> arguments) {
    // Fire-and-forget, exactly as the modal did before: opening the log file
    // never blocks the UI and its failure is ignored.
    Process.run(executable, arguments);
  }

  @override
  Stream<int> get statusStream => manager.statusStream;

  @override
  bool isSiteRunning(int siteId) => manager.isSiteRunning(siteId);

  @override
  Future<bool> startSite(SiteModel site) => manager.startSite(site);

  @override
  Future<bool> stopSite(int siteId) => manager.stopSite(siteId);

  @override
  Future<bool> restartSite(SiteModel site) => manager.restartSite(site);

  @override
  List<String> getLogBuffer(int siteId) => manager.getLogBuffer(siteId);

  @override
  Stream<String> getLogStream(int siteId) => manager.getLogStream(siteId);

  @override
  void clearLogs(int siteId) => manager.clearLogs(siteId);

  @override
  Future<void> openLogFile(String domain) async {
    final logFilePath = p.join(siteLogsDirFor(domain), 'cli_app.log');
    if (!File(logFilePath).existsSync()) return;
    if (Platform.isWindows) {
      _runOpener('cmd.exe', ['/c', 'start', '', logFilePath]);
    } else if (Platform.isMacOS) {
      _runOpener('open', [logFilePath]);
    } else {
      _runOpener('xdg-open', [logFilePath]);
    }
  }

  @override
  Future<void> openTerminal(SiteModel site) async {
    final phpDir = phpDirFor(site);
    final workingDir = site.rootDir;
    if (Platform.isLinux) {
      await launchLinuxTerminal(
        sitePath: workingDir,
        phpDir: phpDir,
        domain: site.domain,
        start: _startLinuxTerminal,
      );
      return;
    }
    final launchSpec = buildTerminalLaunchSpec(
      isLinux: false,
      sitePath: workingDir,
      phpDir: phpDir,
      domain: site.domain,
    );
    await _startPlatformTerminal(
      launchSpec.executable,
      launchSpec.arguments,
      workingDir,
      runInShell: launchSpec.runInShell,
    );
  }
}

/// Builds the platform terminal invocation for [sitePath] with an optional
/// PHP directory on `PATH`.
///
/// Moved verbatim from the Sites table so the exact argv, banner and shell flag
/// stay pinned by the existing terminal fixture.
({String executable, List<String> arguments, bool runInShell})
buildTerminalLaunchSpec({
  required bool isLinux,
  required String sitePath,
  String? phpDir,
  String? domain,
}) {
  final title = domain != null
      ? 'DevStack Terminal for $domain'
      : 'DevStack Terminal';
  if (!isLinux) {
    String psCommand = '';
    if (phpDir != null) {
      psCommand += '\$env:PATH = "$phpDir;" + \$env:PATH; ';
    }
    psCommand += 'Clear-Host; ';
    psCommand +=
        'Write-Host "==========================================" -ForegroundColor Cyan; ';
    psCommand += 'Write-Host " $title" -ForegroundColor White; ';
    psCommand +=
        'Write-Host "==========================================" -ForegroundColor Cyan; ';
    if (phpDir != null) {
      psCommand += 'Write-Host "PHP Path : $phpDir" -ForegroundColor DarkGray; ';
    }
    psCommand +=
        'Write-Host "Site Path: $sitePath" -ForegroundColor DarkGray; ';
    psCommand += 'Write-Host ""; ';
    if (phpDir != null) {
      psCommand += 'php -v; Write-Host ""; ';
    }
    return (
      executable: 'start',
      arguments: ['powershell', '-NoExit', '-Command', psCommand],
      runInShell: true,
    );
  }

  // Keep paths and titles as arguments, not interpolated shell source.
  const bashInit = r'''
printf '%s\n' '==========================================' " $1" \
  '==========================================' "Site Path: $2"
if [ -n "$3" ]; then
  export PATH="$3:$PATH"
  printf '%s\n' "PHP Path : $3"
  php -v
fi
printf '\n'
exec bash
''';

  return (
    executable: 'x-terminal-emulator',
    arguments: [
      '-e',
      'bash',
      '-c',
      bashInit,
      'dev-stack-site-terminal',
      title,
      sitePath,
      phpDir ?? '',
    ],
    runInShell: false,
  );
}

/// Starts the first terminal that works, preserving the previous fallback
/// order and the final error.
Future<void> launchLinuxTerminal({
  required String sitePath,
  String? phpDir,
  String? domain,
  required Future<void> Function(String, List<String>, String) start,
}) async {
  final spec = buildTerminalLaunchSpec(
    isLinux: true,
    sitePath: sitePath,
    phpDir: phpDir,
    domain: domain,
  );
  final command = spec.arguments.sublist(1);
  final candidates = <(String, List<String>)>[
    ('xdg-terminal-exec', command),
    (
      'ptyxis',
      ['--new-window', '--working-directory=$sitePath', '--', ...command],
    ),
    ('gnome-terminal', ['--working-directory=$sitePath', '--', ...command]),
    (spec.executable, spec.arguments),
    ('xterm', spec.arguments),
  ];
  ProcessException? lastError;
  for (final (executable, arguments) in candidates) {
    try {
      await start(executable, arguments, sitePath);
      return;
    } on ProcessException catch (error) {
      lastError = error;
    }
  }
  throw ProcessException(
    'terminal',
    const [],
    'No supported terminal could be started. Last error: $lastError',
  );
}
