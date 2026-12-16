import 'hosts_document.dart';

/// The typed file boundary for the manual hosts editor.
///
/// It is plain Dart on purpose: the native adapter owns the platform path,
/// system encoding, direct-write/elevation fallback and temporary-file
/// cleanup. The controller and its presentation page never see `dart:io`.
abstract interface class HostsDocumentPort {
  /// The hosts file the editor shows in its toolbar.
  String get path;

  /// Reads the whole document.
  ///
  /// Throws [HostsReadException] for an actionable failure; other errors
  /// propagate to the editor's existing "Failed to load file" path.
  Future<HostsDocument> read();

  /// Writes [content] to the hosts target. Returns false when the write was
  /// denied (permission denied or UAC declined).
  Future<bool> write(String content);
}
