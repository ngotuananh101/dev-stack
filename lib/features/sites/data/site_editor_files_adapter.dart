import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import '../../../core/services/ssl_service.dart';
import '../../../shared/utils/log_tail_reader.dart';
import '../domain/site_editor_files.dart';
import '../domain/site_model.dart';
import '../domain/site_validators.dart';
import 'site_paths.dart';

/// The `dart:io` adapter behind [SiteEditorFiles].
///
/// It owns the vhost/certificate paths, domain re-validation before any disk
/// access, the config decode rules (shared with the editor's disk load) and
/// the bounded log-tail read. [ssl] is a lazy getter so binding this provider
/// never obtains the certificate service during composition; only a
/// certificate read resolves it.
final class SiteEditorFilesAdapter implements SiteEditorFiles {
  const SiteEditorFilesAdapter({required this.ssl});

  final SslService Function() ssl;

  /// Same threshold as the editor: larger plain UTF-8 configs decode
  /// tolerantly instead of paying a strict full-file throw/fallback scan.
  static const int _isolateDecodeThreshold = 1024 * 1024;

  /// Mirrors `ConfigCodeEditor`'s Sites disk load: strict UTF-8 for small
  /// files, a lossy char-code fallback for mixed encodings, and malformed
  /// bytes tolerated once the file is large.
  ///
  /// Like the editor, a large plain-UTF-8 file decodes on a background isolate
  /// so the UI isolate does not allocate several megabytes of string during
  /// the frame that opens the tab. Small files stay inline and keep their
  /// strict-then-char-code behavior.
  static Future<String> decodeConfigBytes(List<int> bytes) async {
    if (bytes.length > _isolateDecodeThreshold) {
      final snapshot = List<int>.of(bytes);
      return Isolate.run(() => utf8.decode(snapshot, allowMalformed: true));
    }
    try {
      return utf8.decode(bytes);
    } catch (_) {
      return String.fromCharCodes(bytes);
    }
  }

  @override
  String configPath(String type, String domain) =>
      siteVhostConfigPath(type, domain);

  @override
  Future<Map<String, String>> getConfigs(SiteModel site) async {
    final result = <String, String>{};
    for (final type in siteEditableWebserverTypes) {
      final file = File(siteVhostConfigPath(type, site.domain));
      result[type] = await file.exists() ? await file.readAsString() : '';
    }
    return result;
  }

  @override
  Future<SiteConfigFile> readConfig(SiteModel site, String type) async {
    final file = File(siteVhostConfigPath(type, site.domain));
    if (!await file.exists()) {
      // Existing editor behavior: the config tab creates the vhost file when
      // it does not exist yet, instead of surfacing "File does not exist".
      await file.parent.create(recursive: true);
      await file.writeAsString('');
      return const SiteConfigFile(text: '', byteSize: 0);
    }
    final bytes = await file.readAsBytes();
    return SiteConfigFile(
      text: await decodeConfigBytes(bytes),
      byteSize: bytes.length,
    );
  }

  @override
  Future<void> writeConfig(SiteModel site, String type, String content) async {
    final file = File(siteVhostConfigPath(type, site.domain));
    await file.writeAsString(content);
  }

  @override
  Future<Map<String, String>> getSslFiles(SiteModel site) async {
    validateSiteDomain(site.domain);
    final service = ssl();
    final certFile = File(service.getSiteCertPath(site.domain));
    final keyFile = File(service.getSiteKeyPath(site.domain));

    return {
      'cert': await certFile.exists() ? await certFile.readAsString() : '',
      'key': await keyFile.exists() ? await keyFile.readAsString() : '',
    };
  }

  @override
  Future<void> writeSslFile(
    SiteModel site,
    String type,
    String content,
  ) async {
    validateSiteDomain(site.domain);
    final service = ssl();
    final path = type == 'cert'
        ? service.getSiteCertPath(site.domain)
        : service.getSiteKeyPath(site.domain);
    await File(path).writeAsString(content);
  }

  @override
  Future<String> getLogContent(
    SiteModel site,
    String logId, {
    int lines = 100,
  }) async {
    validateSiteDomain(site.domain);
    final file = siteLogFileFor(site.domain, logId);
    if (!await file.exists()) return 'Log file not found';
    final tail = await readLogTail(
      file,
      maxBytes: kLogTailMaxBytes,
      maxLines: lines,
    );
    if (tail.lines.isEmpty) return 'Log file is empty';
    return tail.lines.join('\n');
  }
}
