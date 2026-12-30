import 'dart:ffi';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/services/background_process.dart';

/// Checksums from the corresponding static.rust-lang.org archive .sha256
/// files. Neither the URL nor the digest trusts a mutable marketplace feed.
class RustHost {
  const RustHost(this.target, this.checksum);
  final String target;
  final String checksum;
  bool get windows => target.endsWith('-windows-msvc');
  String get url =>
      'https://static.rust-lang.org/rustup/archive/1.29.4/$target/rustup-init${windows ? '.exe' : ''}';

  factory RustHost.current() => RustHost.forAbi(Abi.current().toString());
  factory RustHost.forAbi(String abi) => switch (abi) {
    'linux_x64' => const RustHost(
      'x86_64-unknown-linux-gnu',
      'dd881cd289f588cae10e098b675fe77e2dc66cba7246a2ef2381f33a0f363c13',
    ),
    'linux_arm64' => const RustHost(
      'aarch64-unknown-linux-gnu',
      '62688ed6e38d7331725d3d7d6029811188350be85d74f07f6edf22929a8a9125',
    ),
    'windows_x64' => const RustHost(
      'x86_64-pc-windows-msvc',
      '0dc87b5146cae6cc2f7dd73ba0c44d5937cdbb50b3937d6a5bb3b9a8f303876b',
    ),
    'windows_arm64' => const RustHost(
      'aarch64-pc-windows-msvc',
      '0d1c9c7694cc96d5d578fbc014b0dad3ee9672759a8647e2db36198ba9fa8297',
    ),
    _ => throw UnsupportedError('Unsupported Rust host: $abi'),
  };
}

class RustPrerequisites {
  final RustHost host;
  RustPrerequisites(this.host, {Map<String, String>? environment})
    : _environment = environment ?? Platform.environment;
  final Map<String, String> _environment;
  late List<String> _command;

  Future<bool> _hasWindowsSdk(String programFiles, String arch) async {
    final roots = {
      if (_environment['WindowsSdkDir'] case final String dir
          when dir.isNotEmpty)
        dir,
      p.join(programFiles, 'Windows Kits', '10'),
    };
    for (final root in roots) {
      final lib = Directory(p.join(root, 'Lib'));
      if (!await lib.exists()) continue;
      // Both import libraries must belong to the same kit version and target.
      await for (final version in lib.list()) {
        if (version is Directory &&
            await File(p.join(version.path, 'um', arch, 'kernel32.lib'))
                .exists() &&
            await File(p.join(version.path, 'ucrt', arch, 'ucrt.lib'))
                .exists()) {
          return true;
        }
      }
    }
    return false;
  }

  Future<String?> check() async {
    if (host.windows) {
      final programFiles =
          _environment['ProgramFiles(x86)'] ?? r'C:\Program Files (x86)';
      final vswhere = p.join(
        programFiles,
        'Microsoft Visual Studio',
        'Installer',
        'vswhere.exe',
      );
      final arm = host.target.startsWith('aarch64');
      if (File(vswhere).existsSync()) {
        final probe = await BackgroundProcess.run(vswhere, [
          '-products',
          '*',
          '-requires',
          'Microsoft.VisualStudio.Component.VC.Tools.${arm ? 'ARM64' : 'x86.x64'}',
          '-property',
          'installationPath',
        ]);
        if (probe.exitCode == 0 &&
            probe.stdout.toString().trim().isNotEmpty &&
            await _hasWindowsSdk(programFiles, arm ? 'arm64' : 'x64')) {
          return null;
        }
      }
      _command = [
        'winget',
        'install',
        '--exact',
        '--id',
        'Microsoft.VisualStudio.2022.BuildTools',
        '--override',
        '--wait --passive --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended${arm ? ' --add Microsoft.VisualStudio.Component.VC.Tools.ARM64' : ''}',
      ];
    } else {
      if (File('/usr/bin/cc').existsSync() &&
          File('/usr/include/stdlib.h').existsSync() &&
          File('/usr/bin/ld').existsSync()) {
        return null;
      }
      const packages = {
        'apt-get': ['install', '-y', 'build-essential'],
        'dnf': ['install', '-y', 'gcc', 'glibc-devel', 'binutils'],
        'pacman': ['-S', '--needed', '--noconfirm', 'base-devel'],
        'zypper': [
          '--non-interactive',
          'install',
          'gcc',
          'glibc-devel',
          'binutils',
        ],
      };
      final manager = packages.keys
          .where((key) => File('/usr/bin/$key').existsSync())
          .firstOrNull;
      if (manager == null) {
        throw StateError(
          'Install cc, binutils and the C development headers, then retry.',
        );
      }
      _command = ['/usr/bin/$manager', ...packages[manager]!];
    }
    return _command.map((s) => s.contains(' ') ? '"$s"' : s).join(' ');
  }

  Future<void> install() async {
    final args = _command.skip(1).toList();
    final result = host.windows
        ? await BackgroundProcess.run(_command.first, args)
        : await BackgroundProcess.runElevated(_command.first, args);
    if (result.exitCode != 0) {
      throw StateError(
        host.windows
            ? 'Install Visual C++ Build Tools and the Windows SDK, then retry.'
            : 'Build tools installation failed. Run ${_command.join(' ')} manually and retry.',
      );
    }
  }
}
