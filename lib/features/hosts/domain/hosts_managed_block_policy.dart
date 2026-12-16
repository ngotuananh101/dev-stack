/// Pure formatting policy for the PONTA-managed block in a hosts file.
///
/// The manual editor and the managed Sites update both go through this policy,
/// so their formatting cannot drift. It preserves the existing behavior:
/// unrelated lines stay untouched, a block is replaced in document order, a
/// duplicate marker set replaces only the first block, and an absent block is
/// appended after trimming trailing whitespace.
abstract final class HostsManagedBlockPolicy {
  static const String startMarker = '# [PONTA-START]';
  static const String endMarker = '# [PONTA-END]';

  /// Replaces (or appends) the PONTA-managed block in [hostsContent].
  ///
  /// The block is delimited by [startMarker]..[endMarker] in document order.
  /// Using an ordered regex instead of indexOf avoids a RangeError when the
  /// markers are out of order (e.g. a user moved end above start) and avoids
  /// adopting a stale block when a duplicate marker is present.
  static String replace(
    String hostsContent, {
    required List<String> domainLines,
    String startMarker = HostsManagedBlockPolicy.startMarker,
    String endMarker = HostsManagedBlockPolicy.endMarker,
  }) {
    final newBlock = '$startMarker\n${domainLines.join('\n')}\n$endMarker';

    final blockPattern = RegExp(
      '${RegExp.escape(startMarker)}.*?${RegExp.escape(endMarker)}',
      dotAll: true,
    );

    if (blockPattern.hasMatch(hostsContent)) {
      return hostsContent.replaceFirst(blockPattern, newBlock);
    }
    return '${hostsContent.trim()}\n\n$newBlock\n';
  }
}
