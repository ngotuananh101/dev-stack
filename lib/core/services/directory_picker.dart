import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

/// Picks a directory for settings and forms that store native filesystem paths.
Future<String?> pickLocalDirectory({
  String? dialogTitle,
  String? initialDirectory,
}) async {
  final uri = await FilePicker.pickDirectory(
    dialogTitle: dialogTitle,
    initialDirectory: initialDirectory,
  );
  if (uri == null || !uri.isScheme('file')) return null;

  final windows = defaultTargetPlatform == TargetPlatform.windows;
  final path = uri.toFilePath(windows: windows);
  // Uri.directory adds a trailing separator. Return the original path form,
  // including the separator when the user actually selected a filesystem root.
  final context = windows ? p.windows : p.posix;
  final separator = context.separator;
  return path.endsWith(separator) &&
          path.length > context.rootPrefix(path).length
      ? path.substring(0, path.length - 1)
      : path;
}
