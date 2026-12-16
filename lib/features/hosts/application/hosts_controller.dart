import '../domain/hosts_document.dart';
import '../domain/hosts_document_port.dart';

/// Presentation-facing workflow over the hosts document boundary.
///
/// It is stateless and owns no I/O: the injected [HostsDocumentPort] supplies
/// the platform path, system encoding, and privileged write. The controller
/// only translates an actionable read failure into a result the editor can
/// display, so presentation never sees the adapter's exceptions.
final class HostsController {
  const HostsController(this._port);

  final HostsDocumentPort _port;

  /// The hosts file the manual editor shows in its toolbar.
  String get path => _port.path;

  /// Reads the document from the injected source.
  ///
  /// A [HostsReadException] becomes [HostsLoadFailed] with its message;
  /// unexpected errors still propagate to the editor's existing
  /// "Failed to load file" path.
  Future<HostsLoadResult> load() async {
    try {
      return HostsLoaded(await _port.read());
    } on HostsReadException catch (error) {
      return HostsLoadFailed(error.message);
    }
  }

  /// Writes [content] to the hosts target, returning false on denial.
  Future<bool> save(String content) => _port.write(content);
}
