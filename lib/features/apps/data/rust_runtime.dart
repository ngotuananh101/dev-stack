import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart' as dio;
import 'package:path/path.dart' as p;

import '../../../shared/utils/batch_models.dart';
import '../domain/app_installation.dart';
import '../domain/rust.dart';
import 'rust_host.dart';
import 'rust_path.dart';

typedef RustRun = Future<String> Function(
  String executable,
  List<String> args,
  String cwd,
  Map<String, String> env, {
  CancelToken? token,
});

class RustRuntime implements RustTools {
  RustRuntime({
    required String root,
    required this.host,
    required Map<String, String> environment,
    this.download = _download,
    this.run = _run,
  }) : path = RustPath(
         root: root,
         environment: environment,
         windows: host.windows,
       );
  final RustHost host;
  final RustPath path;
  final Future<List<int>> Function(String, CancelToken) download;
  final RustRun run;
  @override
  String get location => path.sdk;
  @override
  String get hostTarget => host.target;
  String _exe(String name) =>
      p.join(path.bin, host.windows ? '$name.exe' : name);
  @override
  String get compiler => _exe('rustc');
  @override
  String get cargo => _exe('cargo');
  @override
  Future<String?> conflict() => path.conflict();
  @override
  Future<void> setPath(bool enabled) async {
    if (enabled) await _checkOwned();
    await path.setEnabled(enabled);
  }

  static Future<List<int>> _download(String url, CancelToken token) async {
    final client = dio.Dio(
      dio.BaseOptions(
        connectTimeout: const Duration(seconds: 20),
        receiveTimeout: const Duration(minutes: 2),
        followRedirects: false,
      ),
    );
    final cancel = dio.CancelToken();
    token.whenCancelled.then((_) => cancel.cancel());
    try {
      final result = await client.get<List<int>>(
        url,
        options: dio.Options(responseType: dio.ResponseType.bytes),
        cancelToken: cancel,
      );
      return result.data!;
    } on dio.DioException {
      if (token.isCancelled) throw InstallationCancelledException();
      rethrow;
    } finally {
      client.close();
    }
  }

  static Future<String> _run(
    String exe,
    List<String> args,
    String cwd,
    Map<String, String> env, {
    CancelToken? token,
  }) async {
    if (token?.isCancelled == true) throw InstallationCancelledException();
    final process = await Process.start(
      exe,
      args,
      workingDirectory: cwd,
      environment: env,
      includeParentEnvironment: false,
    );
    var running = true;
    token?.whenCancelled.then((_) {
      if (running) process.kill();
    });
    // Drain both pipes concurrently and wait for exit before SDK cleanup.
    const decoder = Utf8Decoder(allowMalformed: true);
    final (exitCode, output, errors, _) = await (
      process.exitCode.whenComplete(() {
        running = false;
      }),
      process.stdout.transform(decoder).join(),
      process.stderr.transform(decoder).join(),
      process.stdin.close(),
    ).wait;
    if (token?.isCancelled == true) throw InstallationCancelledException();
    if (exitCode != 0) {
      // Never echo arbitrary Cargo build-script output or private registry URLs.
      final error = const LineSplitter()
          .convert(errors)
          .where((s) => s.startsWith('error:'))
          .firstOrNull;
      final detail =
          error == null ||
              error.contains('://') ||
              p.basenameWithoutExtension(exe) == 'cargo'
          ? ''
          : ' ${error.substring(0, error.length.clamp(0, 240))}';
      throw StateError(
        '${p.basename(exe)} ${args.firstOrNull ?? ''} failed (exit $exitCode).$detail',
      );
    }
    return output;
  }

  Map<String, String> get _env {
    final env = Map<String, String>.of(path.environment);
    env.removeWhere(
      (key, _) =>
          key.toUpperCase().startsWith('RUSTUP_') ||
          const {
            'CARGO_INSTALL_ROOT',
            'CARGO_HOME',
            'PATH',
            'RUSTC',
            'RUSTC_WRAPPER',
            'RUSTC_WORKSPACE_WRAPPER',
          }.contains(key.toUpperCase()),
    );
    return {
      ...env,
      ...path.homes,
      'PATH': [
        path.bin,
        path.cargoBin,
        path.environment['PATH'] ?? '',
      ].join(path.separator),
      'RUSTUP_TERM_COLOR': 'never',
      'CARGO_TERM_COLOR': 'never',
    };
  }

  File get _marker => File(p.join(location, '.devstack-rust'));
  Future<void> _checkDirectories() async {
    for (final dir in [
      path.root,
      location,
      path.bin,
      path.rustup,
      path.cargo,
      path.cargoBin,
    ]) {
      final type = await FileSystemEntity.type(dir, followLinks: false);
      if (type != FileSystemEntityType.notFound &&
          type != FileSystemEntityType.directory) {
        throw StateError('Expected a real directory: $dir');
      }
    }
  }

  Future<void> _checkOwned() async {
    await _checkDirectories();
    if (await FileSystemEntity.type(_marker.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await _marker.readAsString() != 'rust-sdk-v1') {
      throw StateError('Not a DevStack-managed Rust SDK: $location');
    }
  }

  @override
  Future<void> cleanup() async {
    await _checkDirectories();
    if (!await Directory(location).exists()) return;
    await _checkOwned();
    await Directory(location).delete(recursive: true);
  }

  // rustup-init is a multicall executable. Run it as rustup directly, not in
  // self-install mode (which registers a global Windows uninstaller even with
  // --no-modify-path). Proxies live outside the persistent Cargo home.
  static const _proxies = [
    'rustc',
    'rustdoc',
    'cargo',
    'rust-lldb',
    'rust-gdb',
    'rust-gdbgui',
    'rls',
    'cargo-clippy',
    'clippy-driver',
    'cargo-miri',
    'rust-analyzer',
    'rustfmt',
    'cargo-fmt',
  ];
  @override
  Future<void> bootstrap(CancelToken token) async {
    await _checkDirectories();
    if (await Directory(location).exists()) {
      throw StateError('Rust SDK directory already exists: $location');
    }
    final bytes = await download(host.url, token);
    if (token.isCancelled) throw InstallationCancelledException();
    if (sha256.convert(bytes).toString() != host.checksum) {
      throw StateError('Rustup SHA-256 mismatch. Nothing was run.');
    }
    await Directory(path.cargoBin).create(recursive: true);
    await _checkDirectories();
    final staging = await Directory(path.root).createTemp('rust-stage-');
    try {
      final bin = await Directory(p.join(staging.path, 'bin')).create();
      final exe = await File(
        p.join(bin.path, host.windows ? 'rustup.exe' : 'rustup'),
      ).writeAsBytes(bytes, flush: true);
      if (host.windows) {
        await run(
          'powershell.exe',
          [
            '-NoProfile',
            '-NonInteractive',
            '-Command',
            r'''$ErrorActionPreference='Stop'; foreach ($name in $env:DS_RUST_PROXIES.Split(',')) { New-Item -ItemType HardLink -Path ($name + '.exe') -Target 'rustup.exe' | Out-Null }''',
          ],
          bin.path,
          {..._env, 'DS_RUST_PROXIES': _proxies.join(',')},
        );
      } else {
        await run('/bin/chmod', ['755', exe.path], staging.path, _env);
        for (final name in _proxies) {
          await Link(p.join(bin.path, name)).create('rustup');
        }
      }
      await File(p.join(staging.path, '.devstack-rust'))
          .writeAsString('rust-sdk-v1');
      await staging.rename(location);
    } finally {
      if (await staging.exists()) await staging.delete(recursive: true);
    }
    try {
      await _rustup(['set', 'auto-self-update', 'disable']);
    } catch (_) {
      await cleanup();
      rethrow;
    }
  }

  Future<String> _rustup(List<String> args, {CancelToken? token}) =>
      run(_exe('rustup'), args, location, _env, token: token);
  Future<String> _cargo(
    String channel,
    List<String> args, {
    CancelToken? token,
  }) => run(cargo, ['+$channel', ...args], location, _env, token: token);

  @override
  Future<String> verify(String channel) async {
    final version = await run(
      compiler,
      ['+$channel', '--version'],
      location,
      _env,
    );
    final match = RegExp(r'^rustc (\S+)').firstMatch(version);
    if (match == null ||
        !(await _cargo(channel, ['--version'])).startsWith('cargo ')) {
      throw StateError('Rust compiler or Cargo version unavailable.');
    }
    final dir = await Directory(location).createTemp('link-check-');
    try {
      final source = await File(p.join(dir.path, 'main.rs'))
          .writeAsString('fn main() {}');
      await run(
        compiler,
        ['+$channel', source.path, '--out-dir', dir.path],
        location,
        _env,
      );
    } catch (e) {
      throw StateError(
        'Native linking failed. Check ${host.windows ? 'Visual C++ Build Tools and Windows SDK' : 'cc and C development headers'}. $e',
      );
    } finally {
      await dir.delete(recursive: true);
    }
    return match.group(1)!;
  }

  String _short(String name) => name.endsWith('-$hostTarget')
      ? name.substring(0, name.length - hostTarget.length - 1)
      : name;
  @override
  Future<RustChannels> channels() async {
    await _checkOwned();
    final lines = const LineSplitter().convert(
      await _rustup(['toolchain', 'list']),
    );
    final names = <String>[];
    String? current;
    for (final line in lines) {
      if (line.trim().isEmpty) continue;
      final name = _short(line.split(' ').first);
      names.add(name);
      if (line.contains('default)') || line.contains('(default,')) {
        current = name;
      }
    }
    if (current == null) throw StateError('No default Rust toolchain found.');
    return (names: names, current: current);
  }

  @override
  Future<RustState> inspect(RustChannels channels) async {
    final channel = channels.current;
    Future<Map<String, bool>> options(String group) async {
      final output = await _rustup([group, 'list', '--toolchain', channel]);
      return {
        for (final line in const LineSplitter().convert(output))
          if (line.isNotEmpty)
            (group == 'component'
                ? _short(line.split(' ').first)
                : line.split(' ').first): line.contains(
              '(installed)',
            ),
      };
    }

    final packages = await _cargo(channel, [
      'install',
      '--list',
      '--root',
      path.cargo,
    ]);
    final matches = RegExp(
      r'^([A-Za-z0-9_-]+) v([^\s:]+)(?: [^\n]*)?:\r?$',
      multiLine: true,
    ).allMatches(packages);
    return RustState(
      current: channel,
      toolchains: channels.names,
      components: await options('component'),
      targets: await options('target'),
      packages: {for (final m in matches) m.group(1)!: m.group(2)!},
    );
  }

  @override
  Future<void> apply(
    RustAction action,
    String name,
    String channel, {
    CancelToken? token,
  }) async {
    action.validate(name);
    final args = switch (action) {
      RustAction.install => [
        'toolchain',
        'install',
        name,
        '--profile',
        'default',
        '--no-self-update',
      ],
      RustAction.use => ['default', name],
      RustAction.update => ['update', name, '--no-self-update'],
      RustAction.remove => ['toolchain', 'uninstall', name],
      RustAction.addComponent || RustAction.removeComponent => [
        'component',
        action == RustAction.addComponent ? 'add' : 'remove',
        name,
        '--toolchain',
        channel,
      ],
      RustAction.addTarget || RustAction.removeTarget => [
        'target',
        action == RustAction.addTarget ? 'add' : 'remove',
        name,
        '--toolchain',
        channel,
      ],
      RustAction.installPackage || RustAction.removePackage => null,
    };
    if (args != null) {
      await _rustup(args, token: token);
    } else {
      await _cargo(channel, [
        action == RustAction.installPackage ? 'install' : 'uninstall',
        name,
        '--root',
        path.cargo,
      ], token: token);
    }
  }
}
