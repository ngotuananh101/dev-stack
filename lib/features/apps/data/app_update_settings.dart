import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/config/app_config.dart';
import '../domain/app_model.dart';
import 'app_editor_files_adapter.dart';
import 'php_runtime_bundle.dart';

/// Snapshot the editor's config before setup can replace it (notably Apache)
/// or change which file the editor selects (legacy Redis). Never copy binaries.
final class AppUpdateSettings {
  AppUpdateSettings._(this._oldRoot, this._config, this._php);

  final String _oldRoot;
  final String _config;
  final PhpRuntimeBundle? _php;
  static const _editor = AppEditorFilesAdapter();

  static Future<AppUpdateSettings?> capture(
    AppModel app,
    String newRoot,
  ) async {
    final oldRoot = app.location;
    if (!app.isInstalled ||
        oldRoot == null ||
        !p.isWithin(p.join(AppConfig.appsDir, app.appId), oldRoot) ||
        p.equals(oldRoot, newRoot)) {
      return null;
    }
    final path = _editor.configPath(app);
    if (path == null) return null;
    // Versioned database configs travel with the data directory. Other
    // isolated configs are already persistent, except Apache's generated one.
    final isolatedApache =
        app.appId.contains('apache') && p.isWithin(AppConfig.vhostsDir, path);
    if (!isolatedApache && !p.isWithin(oldRoot, path)) return null;
    if (await FileSystemEntity.type(path, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return null;
    }
    final source = File(path);
    await _checkFile(source, isolatedApache ? AppConfig.vhostsDir : oldRoot);
    final php = Platform.isLinux && app.groupName == 'php'
        ? PhpRuntimeBundle.load(oldRoot)
        : null;
    return AppUpdateSettings._(oldRoot, await source.readAsString(), php);
  }

  Future<void> restore(
    AppModel app,
    String version,
    String newRoot,
    void Function(String) log,
  ) async {
    final target = AppModel(
      appId: app.appId,
      name: app.name,
      categories: app.categories,
      groupName: app.groupName,
      location: newRoot,
      installedVersion: version,
    );
    final path = _editor.configPath(target);
    if (path == null) throw StateError('Missing config target for ${app.name}');
    final file = File(path);
    await _checkFile(
      file,
      p.isWithin(newRoot, path) ? newRoot : AppConfig.baseDir,
    );
    var config = _rebase(_config, _oldRoot, newRoot);
    if (app.groupName == 'php') {
      final next = Platform.isLinux ? PhpRuntimeBundle.load(newRoot) : null;
      final previous = _php;
      if (next != null && previous != null) {
        final settings = _PhpBundleSettings(previous, next, log);
        config = settings.migrate(config);
        await settings.restoreScans();
      } else if (next == null) {
        config = _filterFlatExtensions(config, newRoot, log);
      }
    }
    await file.writeAsString(config, flush: true);
    log('Restored settings for ${app.name}.');
  }

  String _filterFlatExtensions(
    String config,
    String newRoot,
    void Function(String) log,
  ) {
    final ext = p.join(newRoot, 'ext');
    bool bundled(String root, String name) => [
      'php_$name.dll',
      'php_$name.so',
      '$name.so',
    ].any((file) => File(p.join(root, 'ext', file)).existsSync());

    return config.replaceAllMapped(PhpIniModules.directive, (match) {
      final value = PhpIniModules.value(match);
      final name = PhpIniModules.name(match);
      final missing = p.isAbsolute(value)
          ? p.isWithin(ext, value) && !File(value).existsSync()
          : p.basename(value) == value &&
                bundled(_oldRoot, name) &&
                !bundled(newRoot, name);
      if (!missing) return match[0]!;
      log('Skipping unavailable PHP extension: $name');
      return ';${match[0]}';
    });
  }
}

// An install named 8.4.2 must not match paths under 8.4.20.
String _rebase(String text, String oldRoot, String newRoot) {
  String replaceRoot(String content, String from, String to) {
    final path = RegExp(
      RegExp.escape(from) + r'''(?=[/\\\s"';,]|$)''',
      caseSensitive: !Platform.isWindows,
    );
    return content.replaceAll(path, to);
  }

  final updated = replaceRoot(text, oldRoot, newRoot);
  if (!Platform.isWindows) return updated;
  return replaceRoot(
    updated,
    oldRoot.replaceAll('\\', '/'),
    newRoot.replaceAll('\\', '/'),
  );
}

/// Do not follow an archive link to read or overwrite an unrelated file.
Future<void> _checkFile(File file, String root) async {
  final type = await FileSystemEntity.type(file.path, followLinks: false);
  final canonicalRoot = await Directory(root).resolveSymbolicLinks();
  final parent = await file.parent.resolveSymbolicLinks();
  if ((type != FileSystemEntityType.file &&
          type != FileSystemEntityType.notFound) ||
      (!p.equals(canonicalRoot, parent) &&
          !p.isWithin(canonicalRoot, parent))) {
    throw FileSystemException('Unsafe settings file', file.path);
  }
}

/// CLI and FPM may have different selections. Keep user scan files under
/// their original names so php-ext can still remove its own entries later.
final class _PhpBundleSettings {
  _PhpBundleSettings(this.old, this.next, this.log);
  final PhpRuntimeBundle old;
  final PhpRuntimeBundle next;
  final void Function(String) log;
  late final _known = old.sharedModules.map((m) => m.name).toSet();
  late final _available = {for (final m in next.sharedModules) m.name: m};

  String migrate(String text) {
    return text.replaceAllMapped(PhpIniModules.directive, (match) {
      final name = PhpIniModules.name(match);
      final module = _available[name];
      if (module == null) {
        if (!_known.contains(name)) return match[0]!;
        log('Skipping unavailable PHP extension: $name');
        return '; Unavailable PHP extension: $name';
      }
      final value = PhpIniModules.value(match);
      final path = p.isAbsolute(value) ? module.path : p.basename(module.path);
      if (value == path && match[0]!.trimLeft().startsWith(module.directive)) {
        return match[0]!;
      }
      return '${module.directive}="$path"';
    });
  }

  Future<void> restoreScans() async {
    for (final key in ['cli_scan_dir', 'fpm_scan_dir']) {
      final target = next.pathFor(key);
      final files = await _readScan(target);
      // An absent entry for a known module means the user disabled it.
      // Retain the new bundle's defaults only for newly introduced modules.
      files.updateAll(
        (_, text) => text.replaceAllMapped(
          PhpIniModules.directive,
          (match) =>
              _known.contains(PhpIniModules.name(match)) ? '' : match[0]!,
        ),
      );
      final previous = await _readScan(old.pathFor(key));
      for (final entry in previous.entries) {
        final text = migrate(_rebase(entry.value, old.root, next.root));
        final defaults = files[entry.key] ?? '';
        final added = PhpIniModules.directive
            .allMatches(defaults)
            .where((m) => _available.containsKey(PhpIniModules.name(m)))
            .map((m) => m[0]!);
        files[entry.key] = [text, ...added].join('\n');
      }
      for (final entry in files.entries) {
        final file = File(p.join(target, entry.key));
        await _checkFile(file, target);
        await file.writeAsString(entry.value);
      }
    }
  }

  Future<Map<String, String>> _readScan(String directory) async {
    final files = <String, String>{};
    await for (final entry in Directory(directory).list(followLinks: false)) {
      if (!entry.path.endsWith('.ini')) continue;
      if (entry is! File) {
        throw FileSystemException('Unsafe PHP scan file', entry.path);
      }
      files[p.basename(entry.path)] = await entry.readAsString();
    }
    return files;
  }
}
