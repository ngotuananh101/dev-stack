/// Typed result of a version lookup, not a repository or transport handle.
class AppVersionInfo {
  final String name;
  final List<String> versions;
  final Map<String, String> downloadUrls;
  final String? latestVersion;

  /// LTS codename/label by version from catalog or Node.js release API.
  /// Example: `24.15.0 -> "Krypton"`. Latest/current releases are not LTS.
  final Map<String, String> ltsLabels;

  const AppVersionInfo({
    required this.name,
    required this.versions,
    required this.downloadUrls,
    this.latestVersion,
    this.ltsLabels = const {},
  });

  bool isLts(String version) => ltsLabels.containsKey(version);

  String? ltsLabel(String version) => ltsLabels[version];
}

/// Node.js LTS window policy.
///
/// Pure date/label computation over metadata the caller fetched: no transport,
/// cache file or platform access lives here.
abstract final class NodeLtsPolicy {
  /// Keeps only LTS lines that are still current: a version stays tagged
  /// while its major's support window has not ended. Node.js keeps several
  /// majors in LTS at once (e.g. 22 and 24 in 2026), so this is per-major,
  /// not "latest LTS only".
  ///
  /// [schedule] maps major keys like `v22` to entries with an `end` date
  /// (nodejs/Release schedule.json). When it is null/empty (offline), the
  /// newest LTS major is kept as a best-effort fallback.
  static Map<String, String> filterCurrentLts(
    Map<String, String> labels,
    Map<String, dynamic>? schedule, {
    DateTime? now,
  }) {
    if (labels.isEmpty) return {};
    final today = now ?? DateTime.now();

    int? majorOf(String version) => int.tryParse(version.split('.').first);

    if (schedule == null || schedule.isEmpty) {
      final newest = labels.keys
          .map(majorOf)
          .whereType<int>()
          .fold<int?>(null, (a, b) => a == null || b > a ? b : a);
      if (newest == null) return labels;
      return Map.fromEntries(
        labels.entries.where((e) => majorOf(e.key) == newest),
      );
    }

    final endByMajor = <int, DateTime>{};
    schedule.forEach((key, value) {
      final major = int.tryParse(key.replaceFirst(RegExp(r'^v'), ''));
      final end = value is Map ? value['end']?.toString() : null;
      if (major == null || end == null || end.isEmpty) return;
      final parsed = DateTime.tryParse(end);
      if (parsed != null) endByMajor[major] = parsed;
    });

    return Map.fromEntries(
      labels.entries.where((e) {
        final major = majorOf(e.key);
        final end = major == null ? null : endByMajor[major];
        // Unknown majors (schedule gap) are dropped rather than guessed.
        return end != null && !today.isAfter(end);
      }),
    );
  }

  /// Derives LTS labels straight from the nodejs/Release schedule: a
  /// catalog version is LTS when its major has an `lts` date that has
  /// passed and an `end` date that has not. Odd majors carry no `lts`
  /// field and are never LTS. This replaces fetching the full release
  /// index (~1 MB) for the common online case.
  static Map<String, String> labelsFromSchedule(
    Map<String, dynamic> schedule,
    List<String> versions, {
    DateTime? now,
  }) {
    if (schedule.isEmpty || versions.isEmpty) return {};
    final today = now ?? DateTime.now();

    final windows = <int, (DateTime, DateTime, String)>{};
    schedule.forEach((key, value) {
      if (value is! Map) return;
      final major = int.tryParse(key.replaceFirst(RegExp(r'^v'), ''));
      final lts = DateTime.tryParse(value['lts']?.toString() ?? '');
      final end = DateTime.tryParse(value['end']?.toString() ?? '');
      final codename = value['codename']?.toString().trim();
      if (major == null ||
          lts == null ||
          end == null ||
          codename == null ||
          codename.isEmpty) {
        return;
      }
      windows[major] = (lts, end, codename);
    });

    final labels = <String, String>{};
    for (final version in versions) {
      final major = int.tryParse(version.split('.').first);
      final window = major == null ? null : windows[major];
      if (window == null) continue;
      final (lts, end, codename) = window;
      if (!today.isBefore(lts) && !today.isAfter(end)) {
        labels[version] = codename;
      }
    }
    return labels;
  }
}
