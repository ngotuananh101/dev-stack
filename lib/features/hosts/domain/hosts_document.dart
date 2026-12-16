/// One complete read of the hosts document.
///
/// [byteSize] is the size of the bytes the adapter read, not the UTF-8 length
/// of [text]: the manual editor sizes its large-file banner from the real file
/// size, including a system-encoded file that does not round-trip to the same
/// number of bytes.
final class HostsDocument {
  const HostsDocument({required this.text, required this.byteSize});

  final String text;
  final int byteSize;
}

/// A read the manual editor can show to the user as-is.
///
/// Adapters throw this only for conditions the user can act on (a missing
/// hosts file); unexpected I/O failures stay exceptions so the editor logs
/// them with its existing "Failed to load file" message.
final class HostsReadException implements Exception {
  const HostsReadException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The outcome of [HostsController.load].
sealed class HostsLoadResult {
  const HostsLoadResult();
}

/// A successful read, with the text and the byte size it came from.
final class HostsLoaded extends HostsLoadResult {
  const HostsLoaded(this.document);

  final HostsDocument document;
}

/// An actionable read failure; [message] is the text the editor displays.
final class HostsLoadFailed extends HostsLoadResult {
  const HostsLoadFailed(this.message);

  final String message;
}
