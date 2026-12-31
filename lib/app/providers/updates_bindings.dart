import 'dart:io';

import 'package:flutter_riverpod/misc.dart' show Override;

import '../../features/updates/application/check_for_updates.dart';
import '../../features/updates/data/github_releases.dart';
import '../../features/updates/domain/release.dart';
import '../../features/updates/presentation/providers/updates_dependencies.dart';

List<Override> updatesOverrides(
  String installed, {
  String? platform,
  Future<Release> Function()? read,
  Future<bool> Function(Release)? open,
}) {
  const releases = GitHubReleases();
  return [
    checkForUpdatesProvider.overrideWithValue(
      CheckForUpdates(
        installed,
        platform ?? Platform.operatingSystem,
        read ?? releases.latest,
      ),
    ),
    openReleaseProvider.overrideWithValue(open ?? releases.open),
  ];
}
