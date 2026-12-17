import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../../../core/database/app_database.dart';
import '../../../core/services/linux_distro_resolver.dart';
import 'sqlite_installed_apps_store.dart';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:dio/dio.dart';

import '../domain/app_model.dart';
import '../domain/installed_app.dart';

import 'package:dev_stack/core/services/log_service.dart';

class AppsRepository {
  final AppDatabase? _database;
  final Dio? _dio;
  final Future<Directory> Function() _supportDirectory;
  List<dynamic>? _freshCatalogEntries;

  AppsRepository([AppDatabase? database]) : this.withDependencies(database);

  AppsRepository.withDependencies(
    AppDatabase? database, {
    this._dio,
    Future<Directory> Function()? supportDirectory,
  }) : _database = database,
       _supportDirectory = supportDirectory ?? getApplicationSupportDirectory;

  SqliteInstalledAppsStore get _store => SqliteInstalledAppsStore(
    _database ?? (throw StateError('AppsRepository requires a database')),
  );

  static bool isSecureCatalogUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !uri.hasScheme) return false;
    return uri.scheme.toLowerCase() == 'https';
  }

  static String catalogFileNameFor({required bool isLinux}) {
    return isLinux ? 'apps-linux.json' : 'apps.json';
  }

  static String _requiredCatalogString(
    Map<dynamic, dynamic> json,
    String field,
    int index,
  ) {
    final value = json[field];
    if (value is String && value.trim().isNotEmpty) return value;
    throw FormatException(
      'Invalid app catalog entry at index $index: "$field" must be a non-empty string',
    );
  }

  static List<AppModel> mergeAppsCatalog(
    List<dynamic> appsJson,
    Map<String, InstalledApp> installedMap, {
    String? mongoDistro,
  }) {
    final target =
        mongoDistro ??
        (Platform.isLinux ? LinuxDistroResolver.resolveMongoDistro() : null);
    return appsJson
        .asMap()
        .entries
        .map((entry) {
          final json = entry.value;
          if (json is! Map) {
            throw FormatException(
              'Invalid app catalog entry at index ${entry.key}: expected an object',
            );
          }
          final appId = _requiredCatalogString(json, 'id', entry.key);
          final name = _requiredCatalogString(json, 'name', entry.key);
          final installed = installedMap[appId];

          List<String> categories = [];
          if (json['category'] is String) {
            categories = [json['category']];
          } else if (json['category'] is List) {
            categories = List<String>.from(json['category']);
          }

          final versionsByDistro = json['versions_by_distro'];
          // When present, the distro map is authoritative. An absent target
          // means there is no supported archive, not a legacy fallback.
          final rawVersions =
              appId == 'mongodb' && target != null && versionsByDistro is Map
              ? versionsByDistro[target]
              : json['versions'];
          final Map<String, dynamic> versionsMap = rawVersions is Map
              ? (Map<String, dynamic>.from(rawVersions)..removeWhere(
                  (_, url) => url is! String || !isSecureCatalogUrl(url),
                ))
              : {};
          final versionKeys = versionsMap.keys.toList();

          // Catalog-level extra metadata (e.g. LTS labels) can live under
          // `extra` / `extra_info`. Prefer installed app overrides when present.
          Map<String, dynamic> catalogExtra = {};
          final rawExtra = json['extra'] ?? json['extra_info'];
          if (rawExtra is Map) {
            catalogExtra = Map<String, dynamic>.from(rawExtra);
          } else if (json['lts'] != null || json['lts_labels'] != null) {
            catalogExtra = {
              if (json['lts'] != null) 'lts': json['lts'],
              if (json['lts_labels'] != null) 'lts_labels': json['lts_labels'],
            };
          }

          String? extraInfoJson = installed?.extraInfoJson;
          if ((extraInfoJson == null || extraInfoJson.isEmpty) &&
              catalogExtra.isNotEmpty) {
            extraInfoJson = jsonEncode(catalogExtra);
          }

          // Parse sha256 checksums if present (Map<version, sha256> or String)
          String? versionSha256Json;
          if (json['sha256'] != null) {
            final rawSha = json['sha256'];
            if (rawSha is Map) {
              versionSha256Json = jsonEncode(rawSha);
            } else if (rawSha is String && rawSha.isNotEmpty) {
              final defaultVer = versionKeys.isNotEmpty
                  ? versionKeys.first
                  : 'latest';
              versionSha256Json = jsonEncode({defaultVer: rawSha});
            }
          }

          return AppModel(
            appId: appId,
            name: name,
            description: json['description'],
            categories: categories,
            groupName: json['group_name'],
            execFile: json['exec_file'],
            cliFile: json['cli_file'],
            versions: versionKeys,
            versionLinksJson: jsonEncode(versionsMap),
            versionSha256Json: versionSha256Json,
            defaultUsername: json['default_username'],
            defaultPassword: json['default_password'],
            // Merge state from DB
            isInstalled: installed != null,
            location: installed?.location,
            status: installed?.status ?? 'not_installed',
            installedVersion: installed?.version,
            installedAt: installed?.installedAt,
            execFilePath: installed?.execFilePath,
            cliFilePath: installed?.cliFilePath,
            isAddedToPath: installed?.addedToPath ?? false,
            autoStartService: installed?.autoStartService ?? false,
            isDefault: installed?.isDefault ?? false,
            extraInfoJson: extraInfoJson,
          );
        })
        .toList()
        .cast<AppModel>();
  }

  static List<dynamic> _catalogEntries(dynamic rawData) {
    final data = rawData is String ? json.decode(rawData) : rawData;
    if (data is! Map || data['apps'] is! List) {
      throw const FormatException('App catalog must contain an "apps" list');
    }
    return data['apps'] as List<dynamic>;
  }

  static List<AppModel> _mergeCatalogEntries(
    List<dynamic> entries,
    Map<String, InstalledApp> installedMap,
  ) {
    try {
      return mergeAppsCatalog(entries, installedMap);
    } on TypeError catch (e) {
      throw FormatException('Invalid app catalog field type: $e');
    }
  }

  Future<List<AppModel>> _mergedAppsFromCatalogEntries(
    List<dynamic> entries,
    Map<String, InstalledApp> installedMap,
    String catalogFileName,
  ) async {
    final merged = _mergeCatalogEntries(entries, installedMap);
    if (!Platform.isLinux ||
        merged.any((app) => app.appId == 'mongodb-compass')) {
      return merged;
    }
    // A valid cache from the legacy Linux feed can predate Compass.
    // Keep all other entries and merge Compass with its saved state.
    final bundled = await _loadBundledCatalog(catalogFileName, installedMap);
    return [
      ...merged,
      ...bundled.where((app) => app.appId == 'mongodb-compass'),
    ];
  }

  Future<File> _catalogCacheFile() async {
    final catalogFileName = catalogFileNameFor(isLinux: Platform.isLinux);
    final supportDir = await _supportDirectory();
    return File(p.join(supportDir.path, catalogFileName));
  }

  Future<List<AppModel>> _loadBundledCatalog(
    String catalogFileName,
    Map<String, InstalledApp> installedMap,
  ) async {
    final response = await rootBundle.loadString(
      'assets/data/$catalogFileName',
    );
    return _mergeCatalogEntries(_catalogEntries(response), installedMap);
  }

  Future<List<AppModel>> getAll() async {
    try {
      final catalogFileName = catalogFileNameFor(isLinux: Platform.isLinux);
      final freshEntries = _freshCatalogEntries;
      _freshCatalogEntries = null;
      final localFile = freshEntries == null ? await _catalogCacheFile() : null;
      final installedApps = _store.list();
      final installedMap = {for (var a in installedApps) a.appId: a};

      if (freshEntries != null) {
        return await _mergedAppsFromCatalogEntries(
          freshEntries,
          installedMap,
          catalogFileName,
        );
      }

      if (localFile != null && await localFile.exists()) {
        AppLogger.info('Loading apps from local storage: ${localFile.path}');
        try {
          return await _mergedAppsFromCatalogEntries(
            _catalogEntries(await localFile.readAsString()),
            installedMap,
            catalogFileName,
          );
        } on FormatException catch (e) {
          // Preserve the invalid file for diagnosis until a valid update
          // replaces it; keep both screens usable with the bundled catalog.
          AppLogger.warning(
            'Ignoring invalid cached $catalogFileName; using bundled catalog: $e',
          );
        }
      }

      AppLogger.info('Loading apps from assets bundle: $catalogFileName');
      return await _loadBundledCatalog(catalogFileName, installedMap);
    } catch (e, stack) {
      AppLogger.error('Error loading apps: $e\n$stack');

      // If it's a RangeError or corruption, try to delete local cache to force a fresh load next time
      if (e is RangeError || e.toString().contains('RangeError')) {
        try {
          final catalogFileName = catalogFileNameFor(isLinux: Platform.isLinux);
          final localFile = await _catalogCacheFile();
          if (await localFile.exists()) {
            await localFile.delete();
            AppLogger.info('Deleted corrupted $catalogFileName');
          }
        } catch (err) {
          AppLogger.error('Failed to delete corrupted catalog: $err');
        }
      }

      rethrow; // Rethrow so the UI can show the error
    }
  }

  Future<void> save(AppModel app) async {
    final installed = InstalledApp(
      appId: app.appId,
      appName: app.name,
      location: app.location ?? '',
      status: app.status ?? 'not_installed',
      version: app.installedVersion,
      installedAt: app.installedAt ?? DateTime.now(),
      execFilePath: app.execFilePath,
      cliFilePath: app.cliFilePath,
      addedToPath: app.isAddedToPath,
      autoStartService: app.autoStartService,
      groupName: app.groupName,
      isDefault: app.isDefault,
      extraInfoJson: app.extraInfoJson,
    );
    _store.save(installed);
  }

  Future<void> setDefaultPhp(String appId) async => _store.setDefaultPhp(appId);

  Future<void> delete(String appId) async => _store.delete(appId);

  Future<void> updateAppListFromUrl(String url) async {
    if (!isSecureCatalogUrl(url)) {
      throw ArgumentError('Catalog URL must use secure HTTPS protocol: $url');
    }
    try {
      final dio =
          _dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 20),
            ),
          );
      final response = await dio.get(url);

      if (response.statusCode == 200) {
        final data = response.data;
        final entries = _catalogEntries(data);
        // Validate the complete download before replacing the working cache.
        _mergeCatalogEntries(entries, const {});
        final jsonString = data is String ? data : jsonEncode(data);

        final localFile = await _catalogCacheFile();
        await localFile.writeAsString(jsonString);

        // Reuse only catalog metadata. getAll still reads installed state.
        _freshCatalogEntries = entries;
        AppLogger.info(
          'Successfully updated apps list (${p.basename(localFile.path)})',
        );
      }
    } catch (e) {
      AppLogger.error('Error updating app list: $e');
      rethrow;
    }
  }
}
