import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../domain/installed_app.dart';
import 'php_runtime_bundle.dart';

/// The launcher invokes musl explicitly, but PHP_BINARY points at the raw CLI.
/// Linux must be able to find the same loader when a child execs it directly.
final class PhpCliInterpreter {
  // Never search PATH (which can include project and user-managed shims).
  static String get _tool {
    final bundled = p.join(
      p.dirname(Platform.resolvedExecutable),
      'libexec',
      'patchelf',
    );
    if (File(bundled).existsSync()) return bundled;
    return const String.fromEnvironment(
      'PONTA_PATCHELF',
      defaultValue: '/usr/bin/patchelf',
    );
  }

  static Future<String> _run(List<String> arguments) async {
    final result = await Process.run(_tool, arguments);
    if (result.exitCode != 0) {
      throw ProcessException(
        _tool,
        arguments,
        result.stderr.toString(),
        result.exitCode,
      );
    }
    return result.stdout.toString().trimRight();
  }

  static Future<void> ensure(PhpRuntimeBundle bundle) async {
    if (!Platform.isLinux) return;
    final binary = File(bundle.pathFor('cli_binary'));
    // Script CLIs already declare their own interpreter via the shebang.
    if (await binary.openRead(0, 2).transform(latin1.decoder).join() == '#!') {
      return;
    }

    final loader = File(bundle.pathFor('musl_loader'));
    if (utf8.encode(loader.path).length >= 4096) {
      throw const FormatException(
        'PHP interpreter path exceeds Linux PATH_MAX.',
      );
    }
    final current = await _run(['--print-interpreter', binary.path]);
    if (current != '/lib/ld-musl-x86_64.so.1' &&
        !(p.isAbsolute(current) &&
            current.endsWith('/${PhpRuntimeBundle.muslLoader}'))) {
      throw FormatException('Unexpected PHP CLI interpreter: $current');
    }
    if ((await loader.stat()).mode & 0x40 == 0) {
      final result = await Process.run('/bin/chmod', ['755', loader.path]);
      if (result.exitCode != 0) {
        throw FileSystemException(
          'Could not make PHP loader executable',
          loader.path,
        );
      }
    }
    if (current == loader.path) return;

    // Stage on the same filesystem. A running process keeps its old inode,
    // and a failed or incomplete patch never replaces the installed CLI.
    final staging = await binary.parent.createTemp('.php-interpreter-');
    try {
      final copy = await binary.copy(p.join(staging.path, 'php'));
      await _run(['--set-interpreter', loader.path, copy.path]);
      if (await _run(['--print-interpreter', copy.path]) != loader.path) {
        throw const FormatException(
          'Could not verify the PHP CLI interpreter.',
        );
      }
      await copy.rename(binary.path);
    } finally {
      await staging.delete(recursive: true);
    }
  }

  /// Only consider registered installations under the managed apps tree.
  /// During migration repair the copy, never the source. Startup reports a
  /// broken installation individually; migration must fail before committing.
  static Future<void> repairInstalled(
    Iterable<InstalledApp> apps,
    String baseDir, {
    String? destination,
    Future<void> Function(String)? onError,
  }) async {
    if (!Platform.isLinux) return;
    final source = p.join(baseDir, 'apps');
    final target = destination ?? baseDir;
    for (final app in apps) {
      if (app.groupName != 'php' || !p.isWithin(source, app.location)) continue;
      try {
        final relative = p.relative(app.location, from: baseDir);
        final location = p.join(target, relative);
        final bundle = PhpRuntimeBundle.load(location);
        if (bundle == null) continue;
        final canonicalBase = await Directory(target).resolveSymbolicLinks();
        if (bundle.root != p.join(canonicalBase, relative) ||
            (app.version != null && app.version != bundle.version)) {
          throw FormatException('Unexpected PHP installation: $location');
        }
        await ensure(bundle);
      } catch (error) {
        if (onError == null) rethrow;
        await onError('Could not repair ${app.appId} PHP_BINARY: $error');
      }
    }
  }
}
