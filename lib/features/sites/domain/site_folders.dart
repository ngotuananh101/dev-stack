/// One direct subfolder of a directory the batch-create flow enumerated.
final class SiteFolder {
  const SiteFolder({required this.name, required this.path});

  /// The folder's basename, used as the default domain.
  final String name;

  /// The folder's absolute path, used as the site root directory.
  final String path;
}

/// The typed filesystem boundary for the Sites batch-create flow.
///
/// Plain Dart on purpose: the adapter owns `dart:io`, so widgets only receive
/// values and report an empty listing. Enumeration keeps the source directory's
/// iteration order rather than sorting, matching the previous inline behavior.
abstract interface class SiteFolderGateway {
  /// Direct subfolders of [path] only (never nested descendants), in the
  /// directory's own iteration order.
  List<SiteFolder> listDirectSubfolders(String path);

  /// Whether [path] exists as a directory. Synchronous so a form validator can
  /// keep its existing synchronous shape.
  bool directoryExists(String path);
}
