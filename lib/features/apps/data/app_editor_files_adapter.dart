import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../../../core/config/app_config.dart';
import '../../../core/services/background_process.dart';
import '../../../core/services/log_service.dart';
import '../domain/app_editor_files.dart';
import '../domain/app_model.dart';
import 'php_settings_provider.dart';
import 'webserver_settings_provider.dart';

/// The `dart:io` adapter behind [AppEditorFiles].
///
/// It owns the per-app config path rules (php.ini, the PostgreSQL/MySQL
/// isolated data dir, the webserver bundle configs, Redis/MongoDB probes),
/// the editor's decode rules and the elevated write, keeping the settings
/// modal free of platform and infrastructure imports.
final class AppEditorFilesAdapter implements AppEditorFiles {
  const AppEditorFilesAdapter();

  /// Same threshold and rule as `ConfigCodeEditor`: larger plain UTF-8
  /// configs decode tolerantly on a background isolate instead of paying a
  /// strict full-file throw/fallback scan on the UI isolate.
  static const int _isolateDecodeThreshold = 1024 * 1024;

  static bool _isPma(AppModel app) => app.appId.toLowerCase() == 'phpmyadmin';

  static bool _isPhp(AppModel app) =>
      (app.groupName == 'php' || app.appId.startsWith('php')) && !_isPma(app);

  static bool _isDb(AppModel app) {
    final id = app.appId.toLowerCase();
    return app.groupName == 'mysql' ||
        app.groupName == 'mariadb' ||
        app.groupName == 'postgresql' ||
        id.contains('mysql') ||
        id.contains('mariadb') ||
        id.contains('postgresql') ||
        _isPma(app);
  }

  static bool _isWebserver(AppModel app) {
    final id = app.appId.toLowerCase();
    return app.groupName == 'webserver' ||
        id.contains('nginx') ||
        id.contains('apache') ||
        id.contains('caddy');
  }

  static bool _isRedis(AppModel app) {
    return app.groupName == 'redis' ||
        app.appId.toLowerCase().contains('redis');
  }

  static bool _isPostgresql(AppModel app) {
    return app.groupName == 'postgresql' ||
        app.appId.toLowerCase().contains('postgresql');
  }

  /// Mirrors `ConfigCodeEditor`'s Sites disk load: strict UTF-8 for small
  /// files, a lossy char-code fallback for mixed encodings, and malformed
  /// bytes tolerated once the file is large.
  static Future<String> decodeConfigBytes(List<int> bytes) async {
    if (bytes.length > _isolateDecodeThreshold) {
      final snapshot = List<int>.of(bytes);
      return Isolate.run(() => utf8.decode(snapshot, allowMalformed: true));
    }
    try {
      return utf8.decode(bytes);
    } catch (_) {
      return String.fromCharCodes(bytes);
    }
  }

  @override
  String? configPath(AppModel app) {
    final location = app.location;
    if (location == null) return null;

    if (_isPhp(app)) return resolvePhpIniPath(app);

    if (_isDb(app)) {
      if (_isPma(app)) return p.join(location, 'config.inc.php');

      final id = app.appId.toLowerCase();
      final isMariaDb = app.groupName == 'mariadb' || id.contains('mariadb');
      if (isMariaDb || id.contains('mysql')) {
        final version = app.installedVersion ?? 'unknown';
        final dataDir = p.join(AppConfig.dataDir, '${app.appId}-$version');
        return p.join(dataDir, 'my.ini');
      }

      if (_isPostgresql(app)) {
        final version = app.installedVersion ?? 'unknown';
        final dataDir = p.join(AppConfig.dataDir, '${app.appId}-$version');
        return p.join(dataDir, 'postgresql.conf');
      }

      return p.join(location, 'my.ini');
    }

    if (_isWebserver(app)) return webserverConfigFileFor(app)?.path;

    if (_isRedis(app)) {
      final isolatedPath = p.join(AppConfig.dataDir, 'redis', 'redis.conf');
      if (File(isolatedPath).existsSync()) return isolatedPath;
      final winPath = p.join(location, 'redis.windows.conf');
      if (File(winPath).existsSync()) return winPath;
      final valkeyPath = p.join(location, 'valkey.conf');
      if (File(valkeyPath).existsSync()) return valkeyPath;
      return p.join(location, 'redis.conf');
    }

    if (app.appId == 'mongodb') {
      final binPath = p.join(location, 'bin', 'mongod.cfg');
      if (File(binPath).existsSync()) return binPath;
      final rootPath = p.join(location, 'mongod.cfg');
      if (File(rootPath).existsSync()) return rootPath;
      return p.join(location, 'mongod.conf');
    }

    if (app.appId == 'rustfs') {
      return p.join(AppConfig.dataDir, 'rustfs', 'config.json');
    }
    if (app.appId == 'meilisearch') return p.join(location, 'config.toml');
    if (app.appId == 'elasticsearch') {
      return p.join(location, 'config', 'elasticsearch.yml');
    }

    return null;
  }

  @override
  Future<AppConfigFile> read(String path) async {
    final file = File(path);
    if (!await file.exists()) {
      throw AppConfigFileMissingException(path);
    }
    final bytes = await file.readAsBytes();
    return AppConfigFile(
      text: await decodeConfigBytes(bytes),
      byteSize: bytes.length,
    );
  }

  @override
  Future<bool> write(String path, String content) async {
    try {
      final success = await BackgroundProcess.writeStringElevated(
        path,
        content,
      );
      if (success) {
        AppLogger.info('Saved config: $path');
        return true;
      }
      AppLogger.error('Failed to save config $path with writeStringElevated');
      return false;
    } catch (e) {
      AppLogger.error('Failed to save config $path: $e');
      return false;
    }
  }
}
