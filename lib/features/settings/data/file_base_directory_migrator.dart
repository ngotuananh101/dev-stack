import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import '../../../core/services/log_service.dart';
import '../../../core/services/path_service.dart';
import '../application/base_directory_ports.dart';

/// Copies and rewrites the data tree during a base-directory migration.
///
/// The path helpers and the copy/rewrite rules moved here from the Settings
/// notifier unchanged, so the migration workflow can stay plain Dart and this
/// adapter keeps all filesystem access in one place.
final class FileBaseDirectoryMigrator implements BaseDirectoryFiles {
  const FileBaseDirectoryMigrator();

  @override
  bool sourceExists(String directory) => Directory(directory).existsSync();

  @override
  Future<void> copy(String oldDir, String newDir) async {
    final target = Directory(newDir);
    if (!target.existsSync()) {
      await target.create(recursive: true);
    }
    await _copyDirectory(Directory(oldDir), target);
  }

  @override
  Future<void> rewriteConfigs(String oldDir, String newDir) async {
    await _rewriteConfigPaths(Directory(newDir), oldDir, newDir);
  }

  /// Replaces [oldDir] with [newDir] inside [value], but only where [oldDir]
  /// appears as a complete path-segment prefix — i.e. followed by a path
  /// separator (`/` or `\`) or the end of the string. This avoids the
  /// substring-replacement corruption that a plain `replaceAll` causes when
  /// [oldDir] is a prefix of [newDir] (e.g. `C:\Dev` -> `C:\DevStack` would
  /// turn `C:\DevStack` into `C:\DevStackStack`) or when an unrelated sibling
  /// path like `C:\DevTools` shares the prefix.
  ///
  /// Both the backslash and forward-slash variants of [oldDir] are matched, so
  /// callers can pass either form and both config styles are handled.
  static String replacePathPrefix(String value, String oldDir, String newDir) {
    String doReplace(String oldForm, String newForm, String input) {
      if (oldForm.isEmpty) return input;
      final escaped = RegExp.escape(oldForm);
      // Match oldForm only when followed by a path separator or end-of-string.
      // `$` (not `\z`) because Dart RegExp does not support `\z`; multiline is
      // off so `$` means absolute end-of-string.
      final re = RegExp(escaped + r'(?=[/\\]|$)');
      return input.replaceAll(re, newForm);
    }

    var out = doReplace(oldDir, newDir, value);
    final oldFwd = oldDir.replaceAll('\\', '/');
    final newFwd = newDir.replaceAll('\\', '/');
    if (oldFwd != oldDir) {
      out = doReplace(oldFwd, newFwd, out);
    }
    return out;
  }

  Future<void> _copyDirectory(Directory source, Directory target) async {
    await for (final entity in source.list(
      recursive: false,
      followLinks: false,
    )) {
      final name = p.basename(entity.path);
      final newPath = p.join(target.path, name);
      if (entity is Link) {
        // Recreate the link instead of silently dropping it: the old code
        // skipped every symlink, so after a migration the new data dir was
        // missing whatever the user (or an installer) had linked in. The link
        // is not followed, so there is no risk of recursing into a cycle; a
        // target that points into the old tree is rewritten to follow the move.
        if (FileSystemEntity.typeSync(newPath) !=
            FileSystemEntityType.notFound) {
          continue; // Already present (a re-run).
        }
        try {
          final rawTarget = await entity.target();
          final absoluteTarget = p.isAbsolute(rawTarget)
              ? rawTarget
              : p.normalize(p.join(entity.parent.path, rawTarget));
          final rewritten = replacePathPrefix(
            absoluteTarget,
            source.path,
            target.path,
          );
          await Link(newPath).create(rewritten);
        } catch (e) {
          AppLogger.warning(
            'Skipping symlink (unreadable): ${entity.path}: $e',
          );
        }
      } else if (entity is File) {
        final isLegacyPowerShellShim =
            p.basename(target.path).toLowerCase() == 'bin' &&
            p.extension(name).toLowerCase() == '.ps1';
        if (isLegacyPowerShellShim) {
          continue;
        }
        await entity.copy(newPath);
      } else if (entity is Directory) {
        final newDir = Directory(newPath);
        if (!newDir.existsSync()) {
          await newDir.create(recursive: true);
        }
        await _copyDirectory(entity, newDir);
      }
    }
  }

  /// Config file extensions that may contain hardcoded paths.
  static const _configExtensions = [
    '.conf', // nginx, apache vhosts
    '.cfg', // mongod.cfg
    '.ini', // php.ini
    '.bat', // shim scripts in bin/
    '.cmd', // shim scripts in bin/
    '.ps1', // PowerShell shim scripts in bin/
    '', // extensionless POSIX shim scripts in bin/
    '.html', // index.html with paths
    '.yaml', // possible config files
    '.yml', // possible config files
    '.toml', // meilisearch config
    '.json', // rustfs config
  ];

  /// Scan all config files in [dir] and replace old paths with new paths.
  /// Handles both Windows backslash and Unix forward-slash path formats.
  ///
  /// Extensionless files are only inspected when they are plausibly text: the
  /// empty-string entry in [_configExtensions] used to match every ELF binary
  /// in `bin/` (php, nginx, mysql, ...), so the migration `readAsString()`ed
  /// tens of megabytes of binaries that can never contain a rewritable path.
  Future<void> _rewriteConfigPaths(
    Directory dir,
    String oldDir,
    String newDir,
  ) async {
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;

      final name = p.basename(entity.path);
      final ext = p.extension(name).toLowerCase();

      if (!_configExtensions.contains(ext)) continue;

      // The top-level bin/php is a generated shell shim, unlike libexec/php.
      final inShimDir =
          Platform.isLinux && entity.parent.path == p.join(newDir, 'bin');
      if (ext.isEmpty) {
        if (!inShimDir && looksLikeBinaryName(name)) continue;
        try {
          if (await looksLikeBinaryFile(entity)) continue;
        } catch (_) {
          continue;
        }
      }

      try {
        String content = await entity.readAsString();

        // Path-segment-aware replacement handles both backslash and
        // forward-slash forms in one pass and avoids prefix-collision
        // corruption (e.g. C:\Dev inside C:\DevStack).
        final generatedShim =
            inShimDir && content.startsWith("#!/usr/bin/env sh\nexec '");
        final rewritten = generatedShim
            ? content.replaceFirst(_quotedPrefix(oldDir), _quotedPrefix(newDir))
            : replacePathPrefix(content, oldDir, newDir);

        if (rewritten != content) {
          await entity.writeAsString(rewritten);
          AppLogger.info('Rewrote paths in: ${entity.path}');
        }
      } catch (e) {
        // Skip binary or unreadable files
        AppLogger.info('Skipping file (unreadable): ${entity.path}');
      }
    }
  }

  // The shim quotes the entire executable path; leave the quote open for
  // the rest of that path, escaping any apostrophes in the new directory.
  static String _quotedPrefix(String dir) {
    final quoted = PathService.shellSingleQuote('$dir/');
    return quoted.substring(0, quoted.length - 1);
  }

  /// Names of extensionless executables outside the managed shim directory.
  @visibleForTesting
  static bool looksLikeBinaryName(String name) {
    const known = {
      'php',
      'php-cgi',
      'php-fpm',
      'nginx',
      'apache',
      'httpd',
      'mysqld',
      'mysql',
      'mariadbd',
      'mariadb',
      'mongod',
      'mongosh',
      'redis-server',
      'redis-cli',
      'postgres',
      'pg_ctl',
      'initdb',
      'psql',
      'caddy',
      'meilisearch',
      'minio',
      'rustfs',
      'supervisord',
      'certutil',
    };
    return known.contains(name.toLowerCase());
  }

  /// Cheap content probe: a NUL byte in the first 4 KB is the standard
  /// heuristic for a binary file (and every ELF starts with one).
  @visibleForTesting
  static Future<bool> looksLikeBinaryFile(File file) async {
    const probeBytes = 4096;
    RandomAccessFile? handle;
    try {
      handle = await file.open();
      final bytes = await handle.read(probeBytes);
      return bytes.contains(0);
    } catch (_) {
      return true;
    } finally {
      try {
        await handle?.close();
      } catch (_) {}
    }
  }
}
