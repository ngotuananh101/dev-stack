import '../domain/app_effects.dart';
import '../domain/app_model.dart';
import '../domain/app_version_info.dart';

/// Version lookup policy above the typed metadata/catalog effects.
///
/// Preserves the existing resolution order:
/// 1. Node.js release schedule derives labels directly (tiny, cached 24h).
/// 2. Node.js release index as a fallback when the schedule is unusable.
/// 3. Catalog `lts` / `lts_labels` as the offline fallback.
///
/// Never infer LTS from "latest" or major numbers. Labels are narrowed to
/// still-supported LTS lines, so EOL majors stop showing a badge.
class AppVersionLookup {
  AppVersionLookup({
    required AppVersionCatalog catalog,
    required AppVersionMetadata metadata,
    DateTime Function()? now,
  }) : this._(catalog, metadata, now ?? DateTime.now);

  AppVersionLookup._(this._catalog, this._metadata, this._now);

  final AppVersionCatalog _catalog;
  final AppVersionMetadata _metadata;
  final DateTime Function() _now;

  Future<AppVersionInfo> lookup(String appId) async {
    final app = await _catalog.findApp(appId);
    final versions = app.versions;
    final ltsLabels = await _resolveLtsLabels(app, versions);

    return AppVersionInfo(
      name: app.name,
      versions: versions,
      downloadUrls: app.versionLinks,
      latestVersion: versions.isNotEmpty ? versions.first : null,
      ltsLabels: ltsLabels,
    );
  }

  Future<Map<String, String>> _resolveLtsLabels(
    AppModel app,
    List<String> versions,
  ) async {
    final appId = app.appId;
    final isNodeApp =
        appId.toLowerCase().contains('nodejs') || appId.toLowerCase() == 'node';

    if (isNodeApp) {
      final schedule = await _metadata.nodeSchedule();
      if (schedule != null) {
        final labels = NodeLtsPolicy.labelsFromSchedule(
          schedule,
          versions,
          now: _now(),
        );
        if (labels.isNotEmpty) return labels;
      }

      final apiLabels = await _metadata.nodeReleaseLtsLabels(versions);
      if (apiLabels.isNotEmpty) {
        return NodeLtsPolicy.filterCurrentLts(apiLabels, schedule, now: _now());
      }
    }

    return catalogLtsLabels(app.extraInfo);
  }

  /// Catalog `lts_labels` / `lts` fallback, preserving the previous parsing.
  static Map<String, String> catalogLtsLabels(Map<String, dynamic> extraInfo) {
    final labels = <String, String>{};

    final rawLabels = extraInfo['lts_labels'];
    if (rawLabels is Map) {
      rawLabels.forEach((key, value) {
        final version = key.toString();
        final label = value?.toString().trim();
        if (version.isNotEmpty && label != null && label.isNotEmpty) {
          labels[version] = label;
        }
      });
    }

    final rawLts = extraInfo['lts'];
    if (rawLts is List) {
      for (final item in rawLts) {
        final version = item.toString();
        labels.putIfAbsent(version, () => 'LTS');
      }
    } else if (rawLts is Map) {
      rawLts.forEach((key, value) {
        final version = key.toString();
        final label = value?.toString().trim();
        labels.putIfAbsent(
          version,
          () => (label != null && label.isNotEmpty) ? label : 'LTS',
        );
      });
    }

    return labels;
  }
}
