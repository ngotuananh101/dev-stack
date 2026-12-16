import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../domain/app_effects.dart';

/// Node.js metadata adapter for LTS labels.
///
/// Transport, URL selection and the 24-hour `node_schedule.json` cache file
/// stay here; the lookup policy receives only decoded maps. Failures are
/// swallowed because the remaining fallbacks live above this boundary.
class NodeVersionMetadata implements AppVersionMetadata {
  NodeVersionMetadata({
    Dio? dio,
    Future<Directory> Function()? supportDirectory,
    DateTime Function()? now,
  }) : this._(
         dio,
         supportDirectory ?? getApplicationSupportDirectory,
         now ?? DateTime.now,
       );

  NodeVersionMetadata._(this._dio, this._supportDirectory, this._now);

  static const _nodeReleaseIndexUrl =
      'https://nodejs.org/download/release/index.json';
  static const _nodeScheduleUrl =
      'https://raw.githubusercontent.com/nodejs/Release/main/schedule.json';

  final Dio? _dio;
  final Future<Directory> Function() _supportDirectory;
  final DateTime Function() _now;

  Dio get _client =>
      _dio ??
      Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 20),
        ),
      );

  /// Node.js release schedule, cached for 24h in the app support directory.
  /// The schedule changes only when a new major ships, so a day-old copy is
  /// always good enough for LTS window checks.
  @override
  Future<Map<String, dynamic>?> nodeSchedule() async {
    try {
      final dir = await _supportDirectory();
      final cacheFile = File(p.join(dir.path, 'node_schedule.json'));
      if (cacheFile.existsSync()) {
        final age = _now().difference(cacheFile.lastModifiedSync());
        if (age < const Duration(hours: 24)) {
          final cached = jsonDecode(cacheFile.readAsStringSync());
          if (cached is Map<String, dynamic>) return cached;
        }
      }

      final response = await _client.get<Map<String, dynamic>>(
        _nodeScheduleUrl,
      );
      final data = response.data;
      if (data != null) {
        try {
          await cacheFile.writeAsString(jsonEncode(data));
        } catch (_) {
          // Cache write failure is not fatal; the fetched copy still works.
        }
      }
      return data;
    } catch (_) {
      // Offline with no cache: caller falls back to the release index.
      return null;
    }
  }

  @override
  Future<Map<String, String>> nodeReleaseLtsLabels(
    List<String> knownVersions,
  ) async {
    try {
      final response = await _client.get<List<dynamic>>(_nodeReleaseIndexUrl);
      final data = response.data;
      if (data == null) return {};

      final known = knownVersions.toSet();
      final labels = <String, String>{};

      for (final item in data) {
        if (item is! Map) continue;
        final versionRaw = item['version']?.toString() ?? '';
        if (versionRaw.isEmpty) continue;
        final version = versionRaw.startsWith('v')
            ? versionRaw.substring(1)
            : versionRaw;

        // Only attach labels for versions present in the app catalog.
        if (known.isNotEmpty && !known.contains(version)) continue;

        final lts = item['lts'];
        if (lts is String && lts.trim().isNotEmpty) {
          labels[version] = lts.trim();
        } else if (lts == true) {
          labels[version] = 'LTS';
        }
      }

      return labels;
    } catch (_) {
      // Offline / network failure: caller falls back to catalog metadata.
      return {};
    }
  }
}
