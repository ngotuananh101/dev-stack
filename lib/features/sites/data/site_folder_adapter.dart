import 'dart:io';

import 'package:path/path.dart' as p;

import '../domain/site_folders.dart';

/// The `dart:io` adapter behind [SiteFolderGateway].
///
/// Enumeration is the existing batch-create behavior: `listSync()` order,
/// direct directories only, and a basename for the default domain.
final class SiteFolderAdapter implements SiteFolderGateway {
  const SiteFolderAdapter();

  @override
  List<SiteFolder> listDirectSubfolders(String path) {
    return [
      for (final entry in Directory(path).listSync())
        if (entry is Directory)
          SiteFolder(name: p.basename(entry.path), path: entry.path),
    ];
  }

  @override
  bool directoryExists(String path) => Directory(path).existsSync();
}
