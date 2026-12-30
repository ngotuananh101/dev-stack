import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/services/background_process.dart';
import '../../../core/services/path_service.dart';

/// rustup proxies need BOTH homes in the same shell as the PATH entry.
/// Generic shims alone would silently select the user's external toolchain.
class RustPath {
  RustPath({
    required this.root,
    required this.environment,
    required this.windows,
  });
  final String root;
  final Map<String, String> environment;
  final bool windows;
  String get sdk => p.join(root, 'sdk');
  String get bin => p.join(sdk, 'bin');
  String get cargo => p.join(root, 'cargo');
  String get cargoBin => p.join(cargo, 'bin');
  String get rustup => p.join(sdk, 'rustup');
  String get _home => environment[windows ? 'USERPROFILE' : 'HOME'] ?? '';
  Map<String, String> get homes => {'CARGO_HOME': cargo, 'RUSTUP_HOME': rustup};
  String get separator => windows ? ';' : ':';

  String? get _foreignHome {
    for (final entry in homes.entries) {
      final value = environment[entry.key];
      if (value != null && value.isNotEmpty && !p.equals(value, entry.value)) {
        return entry.key;
      }
    }
    return null;
  }

  Future<String?> conflict() async {
    if (_foreignHome != null) {
      return '$_foreignHome points elsewhere. PATH cannot be enabled until the conflict is resolved.';
    }
    final dirs = [
      if (_home.isNotEmpty) p.join(_home, '.cargo', 'bin'),
      ...(environment['PATH'] ?? '').split(separator),
    ];
    for (final dir in dirs) {
      if (dir.isEmpty || p.equals(dir, bin) || p.equals(dir, cargoBin)) {
        continue;
      }
      for (final name in ['rustup', 'rustc', 'cargo']) {
        if (await File(p.join(dir, windows ? '$name.exe' : name)).exists()) {
          return 'Another Rust installation was found in $dir. Enabling PATH may shadow it.';
        }
      }
    }
    return null;
  }

  Future<void> setEnabled(bool enabled) async {
    if (enabled && _foreignHome != null) {
      throw StateError(
        '$_foreignHome points elsewhere. Resolve the conflict before enabling PATH.',
      );
    }
    if (root.contains(RegExp(r'[\r\n]')) || root.contains(separator)) {
      throw StateError(
        'The Rust directory contains an invalid PATH character.',
      );
    }
    if (windows) {
      final result = await BackgroundProcess.run(
        'powershell.exe',
        ['-NoProfile', '-NonInteractive', '-Command', _windowsScript],
        environment: {
          'DS_RUST_ENABLED': enabled ? '1' : '0',
          'DS_RUST_CARGO': cargo,
          'DS_RUST_HOME': rustup,
          'DS_RUST_BIN': bin,
          'DS_CARGO_BIN': cargoBin,
        },
      );
      if (result.exitCode != 0) {
        throw StateError(
          'Cannot update Rust PATH. Check your user CARGO_HOME and RUSTUP_HOME settings.',
        );
      }
      return;
    }
    if (_home.isEmpty) throw StateError('HOME is not set.');
    final quote = PathService.shellSingleQuote;
    final block =
        '\n# DevStack Rust\nexport CARGO_HOME=${quote(cargo)}\nexport RUSTUP_HOME=${quote(rustup)}\nexport PATH=${quote('$bin:$cargoBin')}:"\$PATH"\n# End DevStack Rust\n';
    final originals = <File, String?>{};
    final changes = <File, String>{};
    for (final name in PathService.linuxShellProfilePaths(_home)) {
      final file = File(name);
      final exists = await file.exists();
      if (!exists && (!enabled || p.basename(name) != '.profile')) continue;
      final text = exists ? await file.readAsString() : '';
      final other = text.replaceAll(block, '');
      if (enabled &&
          RegExp(
            r'^\s*(?:export\s+)?(?:CARGO_HOME|RUSTUP_HOME)\s*=',
            multiLine: true,
          ).hasMatch(other)) {
        throw StateError('Rust home already configured in $name.');
      }
      final updated = enabled ? '$other$block' : other;
      if (text != updated) {
        originals[file] = exists ? text : null;
        changes[file] = updated;
      }
    }
    final written = <File>[];
    try {
      for (final entry in changes.entries) {
        written.add(entry.key);
        await entry.key.writeAsString(entry.value, flush: true);
      }
    } catch (_) {
      for (final file in written.reversed) {
        final text = originals[file];
        if (text != null) {
          await file.writeAsString(text);
        } else if (await file.exists()) {
          await file.delete();
        }
      }
      rethrow;
    }
  }

  // Compare live user values, not the stale environment inherited at launch.
  // Pass paths as data, never as PowerShell source.
  static const _windowsScript = r'''
$ErrorActionPreference = 'Stop'
$enable = $env:DS_RUST_ENABLED -eq '1'
$homes = @{CARGO_HOME=$env:DS_RUST_CARGO; RUSTUP_HOME=$env:DS_RUST_HOME}
$bins = @($env:DS_RUST_BIN, $env:DS_CARGO_BIN)
$old = @{}
foreach ($k in $homes.Keys) {
  $old[$k] = [Environment]::GetEnvironmentVariable($k, 'User')
  if ($enable -and $old[$k] -and $old[$k] -ne $homes[$k]) { throw 'Rust home conflict' }
}
$path = [Environment]::GetEnvironmentVariable('Path','User')
$parts = @($path -split ';' | Where-Object { $_ -and $_ -notin $bins })
if ($enable) { $parts = $bins + $parts }
try {
  foreach ($k in $homes.Keys) {
    if ($enable) { [Environment]::SetEnvironmentVariable($k,$homes[$k],'User') }
    elseif ($old[$k] -eq $homes[$k]) { [Environment]::SetEnvironmentVariable($k,$null,'User') }
  }
  [Environment]::SetEnvironmentVariable('Path',($parts -join ';'),'User')
} catch {
  foreach ($k in $homes.Keys) { [Environment]::SetEnvironmentVariable($k,$old[$k],'User') }
  throw
}
''';
}
