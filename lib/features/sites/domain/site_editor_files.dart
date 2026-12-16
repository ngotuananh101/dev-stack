import 'site_model.dart';

/// One config read: the decoded text and the byte size it came from.
///
/// The byte size is supplied by the source rather than derived from [text], so
/// a non-UTF-8 file keeps its real size for the editor's large-file banner.
/// Plain Dart so the port can hand it to presentation without exposing
/// `dart:io`.
final class SiteConfigFile {
  const SiteConfigFile({required this.text, required this.byteSize});

  final String text;
  final int byteSize;
}

/// The typed editor-file boundary for Sites config, certificate and log files.
///
/// It is plain Dart on purpose: the adapter owns `dart:io`, the managed vhost
/// and certificate paths, domain re-validation before any disk access, the
/// config decode rules and the bounded log-tail read. The Sites provider and,
/// later, the presentation editor never see `dart:io` for these reads.
abstract interface class SiteEditorFiles {
  /// The absolute vhost path for [type] and [domain]. Throws [ArgumentError]
  /// for an unknown type or a traversal-shaped domain.
  String configPath(String type, String domain);

  /// The editable webserver configs for [site], with `''` for a missing file.
  Future<Map<String, String>> getConfigs(SiteModel site);

  /// Reads one config file with the same semantics as the Sites editor's disk
  /// load: a missing file is created empty (like `createIfMissing`), and the
  /// bytes decode as UTF-8 with the editor's lossy char-code fallback.
  Future<SiteConfigFile> readConfig(SiteModel site, String type);

  /// Writes one config file. The caller owns the webserver restart.
  Future<void> writeConfig(SiteModel site, String type, String content);

  /// The certificate and key files for [site], with `''` for a missing file.
  Future<Map<String, String>> getSslFiles(SiteModel site);

  /// Writes the certificate (`cert`) or key (`key`) file for [site].
  Future<void> writeSslFile(SiteModel site, String type, String content);

  /// Reads the tail of one of [site]'s logs.
  Future<String> getLogContent(
    SiteModel site,
    String logId, {
    int lines = 100,
  });
}
