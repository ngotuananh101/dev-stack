import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/services/background_process.dart';
import '../../../core/services/log_service.dart';
import '../domain/hosts_document.dart';
import '../domain/hosts_document_port.dart';

/// The native adapter behind the manual hosts editor.
///
/// It owns the platform access path, system encoding, direct-write then
/// elevated fallback, temporary-file cleanup, and Linux mode narrowing.
/// [hostsPathOverride] and [isLinuxOverride] exist so tests can target a
/// temporary file with a fake privilege runner; production leaves them null
/// and uses the platform.
final class HostsFileAdapter implements HostsDocumentPort {
  const HostsFileAdapter({this.hostsPathOverride, this.isLinuxOverride});

  final String? hostsPathOverride;
  final bool? isLinuxOverride;

  static String resolveHostsPath({required bool isLinux}) =>
      isLinux ? '/etc/hosts' : r'C:\Windows\System32\drivers\etc\hosts';

  static String get hostsPath => resolveHostsPath(isLinux: Platform.isLinux);

  bool get _onLinux => isLinuxOverride ?? Platform.isLinux;

  @override
  String get path => hostsPathOverride ?? resolveHostsPath(isLinux: _onLinux);

  @override
  Future<HostsDocument> read() async {
    final file = File(path);
    if (!await file.exists()) {
      throw HostsReadException('File does not exist: $path');
    }
    final bytes = await file.readAsBytes();
    return HostsDocument(text: _decode(bytes), byteSize: bytes.length);
  }

  /// Uses the system encoding so non-ASCII comments and hostnames survive,
  /// falling back to a lossy char-code decode for mixed encodings.
  static String _decode(List<int> bytes) {
    try {
      return systemEncoding.decode(bytes);
    } catch (_) {
      return String.fromCharCodes(bytes);
    }
  }

  /// Lenient read for the managed-block update.
  ///
  /// A missing or unreadable file yields an empty document, preserving Sites'
  /// previous `readHostsRaw` fallback. This is deliberately separate from
  /// [read]'s surfaced errors: the manual editor shows the failure, while a
  /// managed update must not block a site operation on a hosts read problem.
  Future<String> readLenient() async {
    try {
      return (await read()).text;
    } on HostsReadException {
      return '';
    } catch (error) {
      AppLogger.error('Error reading hosts raw: $error');
      return '';
    }
  }

  @override
  Future<bool> write(String content) => writeHosts(content);

  /// Writes [content] directly, then through elevation when the direct write
  /// fails. Returns false when both paths are denied.
  Future<bool> writeHosts(
    String content, {
    bool? isLinux,
    bool skipDirectWrite = false,
    Future<ProcessResult> Function(String, List<String>)? runProcess,
  }) async {
    final onLinux = isLinux ?? _onLinux;
    final targetPath = hostsPathOverride ?? resolveHostsPath(isLinux: onLinux);

    // 1. Try writing directly (if app is admin)
    if (!skipDirectWrite) {
      try {
        final file = File(targetPath);
        await file.writeAsString(content);
        return true;
      } catch (e) {
        AppLogger.error('Direct write failed, trying elevation... $e');
      }
    }

    // 2. Elevate only the copy operation.
    Directory? tempDir;
    try {
      tempDir = await Directory.systemTemp.createTemp('ponta_hosts_');
      final tempFile = File(p.join(tempDir.path, 'hosts'));
      await tempFile.writeAsString(content);

      if (onLinux) {
        // Tighten permissions on temporary file to 0600 before elevated copy (VULN-07)
        final runner = runProcess ?? Process.run;
        try {
          final chmodResult = await runner('chmod', ['600', tempFile.path]);
          if (chmodResult.exitCode != 0) {
            AppLogger.warning(
              'chmod 600 returned code ${chmodResult.exitCode}: ${chmodResult.stderr}',
            );
          }
        } catch (e) {
          AppLogger.warning(
            'Could not set permissions 0600 on temp hosts file: $e',
          );
        }

        final result = await BackgroundProcess.runElevated(
          'cp',
          [tempFile.path, targetPath],
          isLinux: true,
          runProcess: runner,
        );

        if (result.exitCode == 0) {
          return true;
        }
        AppLogger.error('Elevated hosts write failed: ${result.stderr}');
      } else {
        final escapedTempPath = tempFile.path.replaceAll("'", "''");
        final escapedHostsPath = targetPath.replaceAll("'", "''");
        final result = await BackgroundProcess.runElevatedPowerShell(
          "Copy-Item -LiteralPath '$escapedTempPath' "
          "-Destination '$escapedHostsPath' -Force",
        );

        if (result.exitCode == 0) {
          return true;
        }
        AppLogger.error('Elevated hosts write failed: ${result.stderr}');
      }
    } catch (e) {
      AppLogger.error('Elevation failed: $e');
    } finally {
      if (tempDir != null && tempDir.existsSync()) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    }

    return false;
  }
}
