import '../domain/hosts_managed_block_policy.dart';

/// Reads the current hosts content for a managed update.
///
/// The injected implementation is the lenient one Sites already used: a read
/// failure yields an empty document instead of surfacing an error, so a managed
/// update never blocks a site operation on a hosts read problem.
typedef HostsBlockRead = Future<String> Function();

/// Writes the complete hosts content for a managed update and reports whether
/// the write succeeded (false on denial).
typedef HostsBlockWrite = Future<bool> Function(String content);

/// The managed-block operation with its file access injected.
///
/// It owns no I/O and no platform knowledge, so Sites can consume it through a
/// narrow capability without receiving the privileged adapter. Formatting is
/// delegated to the one pure [HostsManagedBlockPolicy].
final class HostsManagedBlock {
  const HostsManagedBlock({
    required this.read,
    required this.write,
    this.startMarker = HostsManagedBlockPolicy.startMarker,
    this.endMarker = HostsManagedBlockPolicy.endMarker,
  });

  final HostsBlockRead read;
  final HostsBlockWrite write;
  final String startMarker;
  final String endMarker;

  /// Replaces the managed block with [domainLines] and writes the result.
  ///
  /// Returns the write result unchanged, so a denial keeps its existing
  /// false-on-denial meaning for callers.
  Future<bool> update(List<String> domainLines) async {
    final content = await read();
    final next = HostsManagedBlockPolicy.replace(
      content,
      domainLines: domainLines,
      startMarker: startMarker,
      endMarker: endMarker,
    );
    return write(next);
  }
}
