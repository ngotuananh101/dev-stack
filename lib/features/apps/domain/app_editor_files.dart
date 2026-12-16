import 'app_model.dart';

/// One config read: the decoded text and the byte size it came from.
///
/// The byte size is supplied by the source rather than derived from [text], so
/// a non-UTF-8 file keeps its real size for the editor's large-file banner.
/// Plain Dart so the port can hand it to presentation without exposing
/// `dart:io`.
final class AppConfigFile {
  const AppConfigFile({required this.text, required this.byteSize});

  final String text;
  final int byteSize;
}

/// A read for a path that is not on disk.
///
/// Presentation maps this onto the editor's `File does not exist: <path>`
/// message, preserving the disk-load behavior it replaced.
final class AppConfigFileMissingException implements Exception {
  const AppConfigFileMissingException(this.path);

  final String path;

  @override
  String toString() => 'Config file does not exist: $path';
}

/// The typed editor-file boundary for an app's config tab.
///
/// Plain Dart on purpose: the adapter owns `dart:io`, the per-app path rules
/// (php.ini, my.ini, webserver bundle configs, isolated Redis/PostgreSQL
/// files), the editor's decode rules and the elevated write. The settings
/// modal only presents the resolved path and forwards load/save.
abstract interface class AppEditorFiles {
  /// The config file the settings modal presents for [app], or null when the
  /// app type has no config tab path.
  String? configPath(AppModel app);

  /// Reads [path] with the same semantics as the editor's disk load: the
  /// bytes decode as UTF-8 with the editor's lossy char-code fallback.
  ///
  /// Throws [AppConfigFileMissingException] when the file is absent; other I/O
  /// failures propagate unchanged so the editor's generic failure message
  /// stays intact.
  Future<AppConfigFile> read(String path);

  /// Writes [content] to [path] through the same elevated-write helper and
  /// result handling as before. Returns whether the write succeeded.
  Future<bool> write(String path, String content);
}
