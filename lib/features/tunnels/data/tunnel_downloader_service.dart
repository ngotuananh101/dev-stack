import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;

import '../../../core/config/app_config.dart';

class TunnelDownloaderService {
  TunnelDownloaderService({
    String Function()? baseDirResolver,
    bool Function()? isWindowsResolver,
    Dio? dio,
    Future<ProcessResult> Function(String executable, List<String> arguments)?
    runProcess,
  }) : _baseDirResolver = baseDirResolver ?? (() => AppConfig.baseDir),
       _isWindowsResolver = isWindowsResolver ?? (() => Platform.isWindows),
       _dio = dio ?? Dio(),
       _runProcess = runProcess ?? Process.run;

  final String Function() _baseDirResolver;
  final bool Function() _isWindowsResolver;
  final Dio _dio;
  final Future<ProcessResult> Function(
    String executable,
    List<String> arguments,
  )
  _runProcess;
  int _requestCounter = 0;

  String get tunnelsDir => p.join(_baseDirResolver(), 'bin', 'tunnels');

  String getBinaryPath(String provider) {
    final isWin = _isWindowsResolver();
    switch (provider.toLowerCase()) {
      case 'cloudflare':
        return p.join(tunnelsDir, isWin ? 'cloudflared.exe' : 'cloudflared');
      case 'ngrok':
        return p.join(tunnelsDir, isWin ? 'ngrok.exe' : 'ngrok');
      default:
        throw ArgumentError('Unsupported tunnel provider: $provider');
    }
  }

  Future<bool> isBinaryDownloaded(String provider) async {
    final file = File(getBinaryPath(provider));
    if (!await file.exists()) return false;
    final length = await file.length();
    return length > 0;
  }

  String getDownloadUrl(String provider) {
    final isWin = _isWindowsResolver();
    switch (provider.toLowerCase()) {
      case 'cloudflare':
        return isWin
            ? 'https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-windows-amd64.exe'
            : 'https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64';
      case 'ngrok':
        return isWin
            ? 'https://bin.equinox.io/c/bNyj1mQVY4c/ngrok-v3-stable-windows-amd64.zip'
            : 'https://bin.equinox.io/c/bNyj1mQVY4c/ngrok-v3-stable-linux-amd64.tgz';
      default:
        throw ArgumentError('Unsupported tunnel provider: $provider');
    }
  }

  Future<void> downloadBinary(
    String provider, {
    void Function(double progress)? onProgress,
    Dio? dio,
    CancelToken? cancelToken,
  }) async {
    final client = dio ?? _dio;
    final targetPath = getBinaryPath(provider);
    final targetDir = Directory(tunnelsDir);
    if (!await targetDir.exists()) {
      await targetDir.create(recursive: true);
    }

    final url = getDownloadUrl(provider);
    final isArchive = url.endsWith('.zip') || url.endsWith('.tgz');
    final requestId = ++_requestCounter;
    final tempPath = p.join(tunnelsDir, '.$provider.download.$requestId');
    final stagingPaths = <String>{};

    Future<void> deleteIfExists(String path) async {
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    }

    try {
      await client.download(
        url,
        tempPath,
        cancelToken: cancelToken,
        onReceiveProgress: (received, total) {
          if (total > 0 && onProgress != null) {
            onProgress(received / total);
          }
        },
      );

      final downloadedFile = File(tempPath);
      if (!await downloadedFile.exists() ||
          await downloadedFile.length() == 0) {
        throw StateError('Downloaded tunnel binary is empty');
      }

      String readyPath = tempPath;

      if (isArchive) {
        // Archive (e.g. ngrok .zip or .tgz). Extract to a request-owned file
        // and validate the entry before touching the working executable.
        final bytes = await downloadedFile.readAsBytes();
        final Archive archive;
        if (url.endsWith('.zip')) {
          archive = ZipDecoder().decodeBytes(bytes);
        } else {
          final decompressed = GZipDecoder().decodeBytes(bytes);
          archive = TarDecoder().decodeBytes(decompressed);
        }

        final binName = _isWindowsResolver() ? 'ngrok.exe' : 'ngrok';
        ArchiveFile? binFile;
        for (final file in archive) {
          if (p.basename(file.name) == binName) {
            binFile = file;
            break;
          }
        }

        if (binFile == null) {
          throw StateError(
            'Binary $binName not found inside archive from $url',
          );
        }

        final rawContent = binFile.content;
        // ignore: unnecessary_type_check
        final content = rawContent is List<int>
            ? rawContent
            // ignore: dead_code
            : utf8.encode(rawContent.toString());
        if (content.isEmpty) {
          throw StateError('Extracted tunnel binary is empty');
        }

        final stagePath = '$tempPath.extracted';
        stagingPaths.add(stagePath);
        await File(stagePath).writeAsBytes(content, flush: true);
        readyPath = stagePath;

        if (await downloadedFile.exists()) {
          await downloadedFile.delete();
        }
      }

      // Set permissions on the staged file before promotion so a failure
      // cannot leave the previous executable partially replaced.
      if (!_isWindowsResolver()) {
        await _ensureExecutable(readyPath);
      }

      await _promote(readyPath, targetPath, isWindows: _isWindowsResolver());
      stagingPaths.remove(readyPath);
    } catch (e) {
      for (final path in <String>{tempPath, ...stagingPaths}) {
        try {
          await deleteIfExists(path);
        } catch (_) {
          // Cleanup is best-effort; preserve the original error.
        }
      }
      rethrow;
    }
  }

  Future<void> _ensureExecutable(String path) async {
    final result = await _runProcess('chmod', ['+x', path]);
    if (result.exitCode != 0) {
      throw ProcessException(
        'chmod',
        ['+x', path],
        result.stderr.toString(),
        result.exitCode,
      );
    }
  }

  Future<void> _promote(
    String sourcePath,
    String targetPath, {
    required bool isWindows,
  }) async {
    final source = File(sourcePath);
    final target = File(targetPath);

    if (!isWindows) {
      // rename(2) replaces the destination atomically on POSIX and leaves the
      // previous inode untouched if the rename itself fails.
      await source.rename(targetPath);
      return;
    }

    String? backupPath;
    if (await target.exists()) {
      final candidate =
          '$targetPath.old.${DateTime.now().microsecondsSinceEpoch}';
      await target.rename(candidate);
      backupPath = candidate;
    }

    try {
      await source.rename(targetPath);
    } catch (_) {
      if (backupPath != null) {
        final backup = File(backupPath);
        if (await backup.exists()) {
          try {
            await backup.rename(targetPath);
          } catch (_) {
            // Keep the original promotion error; the backup remains for
            // recovery if restoration also failed.
          }
        }
      }
      rethrow;
    }

    if (backupPath != null) {
      final backup = File(backupPath);
      if (await backup.exists()) {
        await backup.delete();
      }
    }
  }
}
