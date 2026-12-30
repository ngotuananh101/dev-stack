import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:crypto/crypto.dart';
import 'package:archive/archive.dart';
import 'package:archive/archive_io.dart' show extractFileToDisk;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import '../domain/app_model.dart';
import '../domain/app_installation.dart'
    show
        InstallationCancelledException,
        InstallationLogCallback,
        InstallationProgressCallback;
import '../../../core/services/log_service.dart';
import '../../../core/config/app_brand.dart';
import '../../../core/config/app_config.dart';
import '../../../core/config/caddy_config_builder.dart';
import '../../../core/config/nginx_config_builder.dart';
import '../../../core/config/apache_config_builder.dart';
import '../../../core/config/webserver_bind_policy.dart';
import '../../../core/services/ssl_service.dart';
import '../../../core/services/path_service.dart';
import '../../../core/services/linux_distro_resolver.dart';
import 'app_update_settings.dart';
import 'php_cli_interpreter.dart';
import 'php_runtime_bundle.dart';
import 'runtime_bundle.dart';
import 'runtime_sdk_config.dart';

class ChecksumMismatchException implements Exception {
  final String message;
  final String expected;
  final String actual;

  ChecksumMismatchException({
    required this.message,
    required this.expected,
    required this.actual,
  });

  @override
  String toString() =>
      'ChecksumMismatchException: $message (expected: $expected, actual: $actual)';
}

class AppInstallerService {
  final LogService _logger;
  static String get defaultBaseDir => AppConfig.appsDir;
  final Dio _dio;
  final PathService Function() _readPathService;
  final SslService Function() _readSslService;
  final List<AppModel>? Function() _readApps;

  /// Reads whether LAN access is allowed, or null when the caller supplies no
  /// source (tests that never reach a webserver or PostgreSQL config).
  ///
  /// Injected instead of importing the Settings feature: the read is a
  /// composition concern. The PostgreSQL branch keeps its catch-and-default;
  /// the webserver branch lets a failure propagate exactly as before.
  final Future<bool> Function()? _allowLanAccess;

  /// Runtime readers are resolved only by the operations that need them.
  /// Standalone callers that only inspect bundles need no PATH or SSL adapter.
  AppInstallerService(
    this._logger, {
    Dio? dio,
    PathService Function()? readPathService,
    SslService Function()? readSslService,
    List<AppModel>? Function()? readApps,
    Future<bool> Function()? allowLanAccess,
  }) : _readPathService = readPathService ?? _missingPathService,
       _readSslService = readSslService ?? _missingSslService,
       _readApps = readApps ?? _noApps,
       _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 30),
               receiveTimeout: const Duration(minutes: 10),
             ),
           ),
       // Named parameters cannot be private, so the field cannot be an
       // initializing formal with the public parameter name.
       // ignore: prefer_initializing_formals
       _allowLanAccess = allowLanAccess;

  static PathService _missingPathService() =>
      throw StateError('PATH access requires a bound PathService.');

  static SslService _missingSslService() =>
      throw StateError('Webserver configuration requires a bound SslService.');

  static List<AppModel>? _noApps() => null;

  static Future<String> calculateFileChecksum(File file) async {
    final stream = file.openRead();
    final digest = await sha256.bind(stream).first;
    return digest.toString();
  }

  static Future<bool> verifyFileChecksum(
    File file,
    String expectedSha256,
  ) async {
    final actual = (await calculateFileChecksum(file)).toLowerCase();
    final expected = expectedSha256.trim().toLowerCase();
    if (actual != expected) {
      throw ChecksumMismatchException(
        message: 'SHA256 checksum mismatch for downloaded binary ${file.path}',
        expected: expected,
        actual: actual,
      );
    }
    return true;
  }

  @visibleForTesting
  static bool isWebserverApp(AppModel app) {
    final id = app.appId.toLowerCase();
    return app.groupName == 'webserver' ||
        id.contains('nginx') ||
        id.contains('apache') ||
        id.contains('caddy');
  }

  /// Resolves a database maintenance tool inside `<installPath>/bin`,
  /// preferring the Windows `.exe` spelling and falling back to the bare ELF
  /// name so Linux layouts (mysqld, mariadb-install-db, initdb) resolve.
  @visibleForTesting
  static String resolveDbTool(String installPath, String name) {
    final bin = p.join(installPath, 'bin');
    final exe = File(p.join(bin, '$name.exe'));
    if (exe.existsSync()) return exe.path;
    return p.join(bin, name);
  }

  @visibleForTesting
  static List<String> buildTarExtractArgs(
    String archivePath,
    String destDir, {
    bool stripComponents = false,
  }) {
    return [
      '-xf',
      archivePath,
      '-C',
      destDir,
      if (stripComponents) '--strip-components=1',
    ];
  }

  @visibleForTesting
  static bool isTarArchive(String urlOrPath) {
    if (urlOrPath.isEmpty) return false;
    final uri = Uri.tryParse(urlOrPath);
    final path = (uri != null && uri.path.isNotEmpty) ? uri.path : urlOrPath;
    final lower = path.toLowerCase();
    return lower.endsWith('.tar.gz') ||
        lower.endsWith('.tar.xz') ||
        lower.endsWith('.tar.bz2') ||
        lower.endsWith('.tgz') ||
        lower.endsWith('.tar');
  }

  /// Checks if a tar entry path is safe from path traversal vulnerabilities.
  /// Rejects paths that are empty, whitespace, absolute (/ or \), contain
  /// Windows drive letters (e.g. C:), or contain '..' directory traversal segments.
  @visibleForTesting
  static bool isSafeTarEntry(String entryPath) {
    final trimmed = entryPath.trim();
    if (trimmed.isEmpty) return false;

    // Reject absolute paths starting with / or \
    if (trimmed.startsWith('/') || trimmed.startsWith(r'\')) return false;

    // Reject paths with Windows drive letters (e.g. C:, D:)
    if (RegExp(r'^[a-zA-Z]:').hasMatch(trimmed)) return false;

    // Normalize and split by both POSIX and Windows separators
    final normalized = trimmed.replaceAll(r'\', '/');
    final segments = normalized.split('/');

    for (final seg in segments) {
      if (seg == '..') return false;
    }

    return true;
  }

  /// Validates that all entries in a tar archive listing are safe.
  @visibleForTesting
  static bool validateTarEntries(List<String> entries) {
    if (entries.isEmpty) return false;
    for (final entry in entries) {
      if (!isSafeTarEntry(entry)) return false;
    }
    return true;
  }

  /// Lists entries in a tar archive via `tar -tf <archivePath>`.
  @visibleForTesting
  static Future<List<String>> listTarEntries(
    String archivePath, {
    Future<ProcessResult> Function(String, List<String>)? runProcess,
  }) async {
    final runner = runProcess ?? Process.run;
    final result = await runner('tar', ['-tf', archivePath]);
    if (result.exitCode != 0) {
      throw Exception('Failed to list tar entries: ${result.stderr}');
    }
    final output = result.stdout.toString();
    return const LineSplitter()
        .convert(output)
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
  }

  @visibleForTesting
  static Future<void> ensureLinuxPermissions(
    String targetPath, {
    Future<ProcessResult> Function(String, List<String>)? runProcess,
    Function(String)? logInfo,
  }) async {
    final runner = runProcess ?? Process.run;
    try {
      final res = await runner('chmod', ['-R', 'u+rwX,go+rX,go-w', targetPath]);
      if (res.exitCode != 0) {
        logInfo?.call('chmod returned code ${res.exitCode}: ${res.stderr}');
      }
    } catch (e) {
      logInfo?.call('Warning: Could not set permissions on $targetPath: $e');
    }
  }

  static Future<void> ensureLinuxExecutablePermissions(
    String filePath, {
    Future<ProcessResult> Function(String, List<String>)? runProcess,
    Function(String)? logInfo,
    bool? isLinuxOverride,
  }) async {
    final isLinux = isLinuxOverride ?? Platform.isLinux;
    if (!isLinux) return;

    final type = FileSystemEntity.typeSync(filePath);
    if (type == FileSystemEntityType.notFound) {
      logInfo?.call(
        'Warning: File not found at $filePath to set executable permissions',
      );
      return;
    }

    final runner = runProcess ?? Process.run;
    try {
      final res = await runner('chmod', ['u+x', filePath]);
      if (res.exitCode != 0) {
        logInfo?.call(
          'Warning: chmod u+x failed on $filePath (code ${res.exitCode}): ${res.stderr}',
        );
      } else {
        logInfo?.call('Ensured executable permission on $filePath');
      }
    } catch (e) {
      logInfo?.call(
        'Warning: Could not set executable permission on $filePath: $e',
      );
    }
  }

  String _generateSecret({int length = 32}) {
    final random = Random.secure();
    final bytes = List<int>.generate(length, (_) => random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  Future<String> install(
    AppModel app,
    String version, {
    InstallationProgressCallback? onProgress,
    InstallationLogCallback? onLog,
    Future<ProcessResult> Function(String, List<String>)? runProcess,
    CancelToken? cancelToken,
  }) async {
    void logInfo(String msg) {
      _logger.info(msg);
      onLog?.call(msg);
    }

    void logError(String msg) {
      _logger.error(msg);
      onLog?.call('ERROR: $msg');
    }

    final rawUrl = app.versionLinks[version];
    if (rawUrl == null || rawUrl.isEmpty) {
      _logger.error('Download URL for ${app.name} version $version not found.');
      throw Exception('Download URL for version $version not found.');
    }

    final url = LinuxDistroResolver.resolveUrl(rawUrl);

    final installPath = p.join(defaultBaseDir, app.appId, version);
    final directory = Directory(installPath);
    if (!directory.existsSync()) {
      directory.createSync(recursive: true);
    }

    // 2. Download
    logInfo('Starting installation for ${app.name} ($version)');
    onProgress?.call(0.1, 'Downloading...');

    final uri = Uri.parse(url);
    final isTar = isTarArchive(url);
    final extension = isTar ? '.tar' : p.extension(uri.path).toLowerCase();
    final isZip = extension == '.zip';
    final isExe = extension == '.exe';
    // Raw prebuilt Linux binaries (e.g. meilisearch) arrive with no archive
    // extension; on Windows the legacy fallback treats unknown types as ZIP.
    final isRawBinary = Platform.isLinux && !isTar && !isZip && !isExe;
    final downloadExt = extension.isEmpty ? '.bin' : extension;

    final tempDir = await Directory.systemTemp.createTemp(
      'ponta-${app.appId}-',
    );
    final tempFile = File(p.join(tempDir.path, 'download$downloadExt'));

    try {
      // Step 2: Download payload
      final expectedSha256 = app.versionSha256[version];
      await _downloadPayload(
        url,
        tempFile,
        onProgress,
        logInfo,
        expectedSha256: expectedSha256,
        cancelToken: cancelToken,
      );

      // Everything past the download is local work (extract, detect, configure)
      // that cannot be interrupted mid-file; honour a cancel between steps so a
      // user who cancelled while the download finished does not get a surprise
      // half-installed app.
      _throwIfCancelled(cancelToken);

      // Step 3: Extract payload
      await _extractPayload(
        app: app,
        tempFile: tempFile,
        installPath: installPath,
        uri: uri,
        isTar: isTar,
        isZip: isZip,
        isExe: isExe,
        isRawBinary: isRawBinary,
        extension: extension,
        onProgress: onProgress,
        onLog: onLog,
        logInfo: logInfo,
        logError: logError,
      );

      // Step 4: Flatten directory if needed
      _throwIfCancelled(cancelToken);
      onProgress?.call(0.92, 'Preparing files...');
      await _flattenDirectory(installPath, logInfo);

      // Step 5: Detect executable and CLI files
      _throwIfCancelled(cancelToken);
      logInfo('Detecting executable and CLI files...');
      onProgress?.call(0.94, 'Detecting files...');
      if (Platform.isLinux &&
          app.groupName == 'php' &&
          FileSystemEntity.typeSync(
                p.join(installPath, 'manifest.json'),
                followLinks: false,
              ) !=
              FileSystemEntityType.notFound) {
        await configurePhpBundle(app, installPath, version, logInfo);
      } else {
        final detected = await _detectFiles(
          installPath,
          app.execFile,
          app.cliFile,
          logInfo,
        );
        app.execFilePath = detected['exec'];
        app.cliFilePath = detected['cli'];
      }

      if (Platform.isLinux &&
          app.appId == 'mongodb-compass' &&
          app.execFilePath == null) {
        throw FileSystemException('Compass executable not found', installPath);
      }

      // Step 6: Post-installation configurations
      final settings = await AppUpdateSettings.capture(app, installPath);
      await _configureDatabases(app, version, installPath, onProgress, logInfo);
      await _configureRuntimes(app, installPath, onProgress, logInfo);
      await _configureStorages(app, installPath, onProgress, logInfo);
      await _configureServices(app, installPath, onProgress, logInfo);
      // Fail before the workflow persists the new version or deletes the old one.
      await settings?.restore(app, version, installPath, logInfo);

      logInfo('Successfully installed ${app.name} to $installPath');
      onProgress?.call(1.0, 'Completed');
      return installPath;
    } catch (e) {
      logError('Installation failed for ${app.name}: $e');
      rethrow;
    } finally {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    }
  }

  /// Throws [InstallationCancelledException] when [token] has been cancelled.
  /// Used at step boundaries, where interrupting is safe.
  void _throwIfCancelled(CancelToken? token) {
    if (token != null && token.isCancelled) {
      throw InstallationCancelledException();
    }
  }

  Future<void> _downloadPayload(
    String url,
    File tempFile,
    InstallationProgressCallback? onProgress,
    void Function(String) logInfo, {
    String? expectedSha256,
    CancelToken? cancelToken,
  }) async {
    try {
      await _dio.download(
        url,
        tempFile.path,
        cancelToken: cancelToken,
        onReceiveProgress: (received, total) {
          if (total != -1) {
            final progress = (received / total) * 0.7 + 0.1; // 10% to 80%
            onProgress?.call(
              progress,
              'Downloading...',
              downloadedBytes: received,
              totalBytes: total,
            );
          }
        },
      );
    } on DioException catch (e) {
      // A cancelled download is a deliberate stop, not a network failure.
      if (e.type == DioExceptionType.cancel || CancelToken.isCancel(e)) {
        throw InstallationCancelledException();
      }
      rethrow;
    }
    logInfo('Download completed');
    onProgress?.call(0.8, 'Download completed');

    if (expectedSha256 != null && expectedSha256.isNotEmpty) {
      logInfo('Verifying SHA256 checksum...');
      onProgress?.call(0.82, 'Verifying checksum...');
      await verifyFileChecksum(tempFile, expectedSha256);
      logInfo('SHA256 checksum verified successfully ($expectedSha256)');
    }
  }

  Future<void> _extractPayload({
    required AppModel app,
    required File tempFile,
    required String installPath,
    required Uri uri,
    required bool isTar,
    required bool isZip,
    required bool isExe,
    required bool isRawBinary,
    required String extension,
    InstallationProgressCallback? onProgress,
    InstallationLogCallback? onLog,
    required void Function(String) logInfo,
    required void Function(String) logError,
  }) async {
    if (isRawBinary) {
      await _installRawBinary(
        app: app,
        tempFile: tempFile,
        installPath: installPath,
        uri: uri,
        onProgress: onProgress,
        logInfo: logInfo,
      );
    } else if (isTar) {
      await _installFromTar(
        app: app,
        tempFile: tempFile,
        installPath: installPath,
        onProgress: onProgress,
        logInfo: logInfo,
        logError: logError,
      );
    } else if (isZip) {
      await _installFromZip(
        app: app,
        tempFile: tempFile,
        installPath: installPath,
        onProgress: onProgress,
        onLog: onLog,
        logInfo: logInfo,
      );
    } else if (isExe) {
      await _installFromExe(
        app: app,
        tempFile: tempFile,
        installPath: installPath,
        uri: uri,
        onProgress: onProgress,
        logInfo: logInfo,
      );
    } else {
      // Fallback for other formats or if extension is missing
      // Assume ZIP to maintain backward compatibility
      logInfo(
        'Format $extension not explicitly handled, attempting ZIP extraction...',
      );
      try {
        await _installFromZip(
          app: app,
          tempFile: tempFile,
          installPath: installPath,
          onProgress: onProgress,
          onLog: onLog,
          logInfo: logInfo,
        );
      } catch (e) {
        logError('Failed to extract as ZIP: $e');
        rethrow;
      }
    }
  }

  Future<void> _installRawBinary({
    required AppModel app,
    required File tempFile,
    required String installPath,
    required Uri uri,
    InstallationProgressCallback? onProgress,
    required void Function(String) logInfo,
  }) async {
    logInfo('Handling raw Linux binary for ${app.name}');
    onProgress?.call(0.85, 'Moving binary...');
    final fileName = app.execFile ?? p.basename(uri.path);
    final targetFile = File(p.join(installPath, fileName));
    await tempFile.copy(targetFile.path);
    await ensureLinuxPermissions(installPath, logInfo: logInfo);
    await ensureLinuxExecutablePermissions(targetFile.path, logInfo: logInfo);
    onProgress?.call(0.9, 'Binary ready');
  }

  @visibleForTesting
  Future<void> installFromTarForTesting({
    required AppModel app,
    required File tempFile,
    required String installPath,
    required void Function(String) logInfo,
    required void Function(String) logError,
  }) => _installFromTar(
    app: app,
    tempFile: tempFile,
    installPath: installPath,
    logInfo: logInfo,
    logError: logError,
  );

  Future<void> _installFromTar({
    required AppModel app,
    required File tempFile,
    required String installPath,
    InstallationProgressCallback? onProgress,
    required void Function(String) logInfo,
    required void Function(String) logError,
  }) async {
    logInfo('Extracting tar archive for ${app.name}');
    onProgress?.call(0.82, 'Extracting...');

    // Validate the entry list against path traversal (VULN-08) before writing
    // anything. The listing needs a `tar` binary; when it is missing, the
    // extractor still refuses entries that resolve outside the target, so the
    // install degrades to a slower check instead of failing outright.
    try {
      final entries = await listTarEntries(tempFile.path);
      if (!validateTarEntries(entries)) {
        logError('Path traversal detected in tar archive for ${app.name}');
        throw Exception(
          'Security error: Tar archive contains unsafe entry paths (path traversal attempt)',
        );
      }
      await Directory(installPath).create(recursive: true);
      final args = buildTarExtractArgs(tempFile.path, installPath);
      final result = await Process.run('tar', args);
      if (result.exitCode != 0) {
        logError(
          'Tar extraction failed (exit code ${result.exitCode}): ${result.stderr}',
        );
        throw Exception('Tar extraction failed: ${result.stderr}');
      }
    } catch (e) {
      if (e is Exception && e.toString().contains('Security error')) {
        rethrow;
      }
      if (e is Exception && e.toString().contains('Tar extraction failed')) {
        rethrow;
      }
      // No system tar: `archive` decodes .tar.gz/.tar.xz/.tar.bz2 itself and
      // writes entries through the same path-traversal checks.
      logInfo(
        'System tar unavailable ($e); extracting with the built-in decoder',
      );
      final summary = await _extractArchiveInBackground(
        tempFile.path,
        installPath,
      );
      logInfo('Extracted ${summary.fileCount} files from the archive');
      for (final skipped in summary.skippedEntries) {
        logInfo('Skipped unsafe entry: $skipped');
      }
    }

    if (Platform.isLinux) {
      await ensureLinuxPermissions(installPath, logInfo: logInfo);
    }
    onProgress?.call(0.9, 'Extracted');
  }

  Future<void> _installFromZip({
    required AppModel app,
    required File tempFile,
    required String installPath,
    InstallationProgressCallback? onProgress,
    InstallationLogCallback? onLog,
    required void Function(String) logInfo,
  }) async {
    logInfo('Extracting ZIP for ${app.name}');
    onProgress?.call(0.82, 'Extracting...');
    // Streams entries out of the file on disk: a Flutter SDK zip is ~1.9 GB,
    // and holding it (plus the inflated copy) in memory exhausted the isolate.
    final summary = await _extractArchiveInBackground(
      tempFile.path,
      installPath,
    );
    onLog?.call(
      'Extracted ${summary.fileCount} files'
      '${summary.directoryCount > 0 ? ' and ${summary.directoryCount} directories' : ''}',
    );
    for (final skipped in summary.skippedEntries) {
      onLog?.call('Skipped unsafe entry: $skipped');
    }
    if (Platform.isLinux) {
      await ensureLinuxPermissions(installPath, logInfo: logInfo);
    }
    onProgress?.call(0.9, 'Extracted');
  }

  Future<void> _installFromExe({
    required AppModel app,
    required File tempFile,
    required String installPath,
    required Uri uri,
    InstallationProgressCallback? onProgress,
    required void Function(String) logInfo,
  }) async {
    logInfo('Handling executable binary for ${app.name}');
    onProgress?.call(0.85, 'Moving binary...');

    final fileName = app.execFile ?? p.basename(uri.path);
    final targetFile = File(p.join(installPath, fileName));

    logInfo('Copying binary to: ${targetFile.path}');
    await tempFile.copy(targetFile.path);
    if (Platform.isLinux) {
      await ensureLinuxPermissions(installPath, logInfo: logInfo);
    }
    await ensureLinuxExecutablePermissions(targetFile.path, logInfo: logInfo);
    onProgress?.call(0.9, 'Binary ready');
  }

  /// Reads the LAN-access policy for the PostgreSQL first run.
  ///
  /// Unlike the webserver branch, a failed Settings read must not abort an
  /// otherwise valid install: the cluster is configured local-only and the
  /// reason is logged.
  @visibleForTesting
  Future<bool> resolvePostgresqlLanAccess(void Function(String) logInfo) async {
    try {
      return await _allowLanAccess?.call() ?? false;
    } catch (e) {
      logInfo('Could not read LAN access setting: $e');
      return false;
    }
  }

  Future<void> _configureDatabases(
    AppModel app,
    String version,
    String installPath,
    InstallationProgressCallback? onProgress,
    void Function(String) logInfo,
  ) async {
    if (app.appId.contains('mysql') || app.appId.contains('mariadb')) {
      onProgress?.call(0.96, 'Initializing database...');
      await _initializeDatabase(app, version, installPath, logInfo);
    }

    if (app.appId.contains('postgresql')) {
      onProgress?.call(0.96, 'Initializing PostgreSQL...');
      final allowLan = await resolvePostgresqlLanAccess(logInfo);
      await configureIsolatedPostgresql(
        app,
        version,
        resolveDbTool(installPath, 'initdb'),
        logInfo,
        allowLanAccess: allowLan,
      );
    }

    // A portable Redis bundle carries no `redis.conf`, but the service manager
    // launches `redis-server` with one; without it the server exits
    // immediately. Only Linux uses the portable bundle.
    if (Platform.isLinux && app.appId == 'redis') {
      onProgress?.call(0.96, 'Configuring Redis...');
      await configureIsolatedRedis(app, logInfo);
    }
  }

  /// Wires a Go, Flutter or JDK SDK into the user's environment.
  ///
  /// All three archives extract to a single top-level directory that
  /// [_flattenDirectory] removes, so everything lands directly in
  /// [installPath]. Go then needs `GOROOT` and its `bin/` on `PATH`; the JDK
  /// needs `JAVA_HOME` and its `bin/`; Flutter needs its `bin/` on `PATH` and
  /// one successful launcher run to prove the extraction is complete.
  ///
  /// Environment wiring happens first and is never rolled back when the check
  /// fails: the SDK is on disk either way, and a `PATH` the user can retry
  /// against beats an unpacked SDK nothing points at.
  @visibleForTesting
  static Future<void> configureSdkRuntime({
    required String appId,
    required String installPath,
    required bool isWindows,
    required void Function(String) logInfo,
    required Future<void> Function(String, String) setEnvVar,
    required Future<void> Function(String, {bool append}) addPathDir,
    Future<ProcessResult> Function(
          String,
          List<String>, {
          bool runInShell,
          Map<String, String>? environment,
          Encoding stdoutEncoding,
        })
        run =
        Process.run,
  }) async {
    final config = RuntimeSdkConfig.forApp(appId, installPath);
    if (config == null) return;

    for (final entry in config.envVars.entries) {
      await setEnvVar(entry.key, entry.value);
    }
    for (final dir in config.pathDirs) {
      await addPathDir(dir);
    }

    final launcher = p.join(
      installPath,
      'bin',
      RuntimeSdkConfig.launcherFile(appId, isWindows: isWindows) ?? appId,
    );
    if (appId == 'go') {
      logInfo('${config.shims.join(", ")} added to PATH.');
      try {
        // Profile updates do not replace this process's previous GOROOT.
        final result = await run(
          launcher,
          const ['env', '-json', 'GOBIN', 'GOPATH'],
          environment: {...config.envVars, 'GOTOOLCHAIN': 'local'},
          stdoutEncoding: utf8,
        );
        if (result.exitCode != 0) {
          logInfo(
            'Warning: go env exited with ${result.exitCode}; skipping Go tools PATH.',
          );
          return;
        }
        final dir = RuntimeSdkConfig.goToolsDir(
          jsonDecode(result.stdout as String) as Map<String, dynamic>,
          isWindows: isWindows,
        );
        if (dir == null) {
          logInfo('Warning: go env returned no valid Go tools directory.');
        } else {
          await addPathDir(dir, append: true);
        }
      } catch (e) {
        logInfo('Warning: could not configure Go tools PATH: $e');
      }
      return;
    }
    final warmup = RuntimeSdkConfig.warmupCommand(
      appId,
      launcher,
      isWindows: isWindows,
    );
    if (warmup == null) {
      logInfo('${config.shims.join(", ")} added to PATH.');
      return;
    }

    if (!File(launcher).existsSync()) {
      logInfo(
        'Warning: expected the $appId launcher at $launcher but it is missing; '
        'the archive may be incomplete.',
      );
      return;
    }

    logInfo('Checking that $appId starts...');
    try {
      final result = await run(
        warmup.executable,
        warmup.arguments,
        runInShell: warmup.runInShell,
      );
      if (result.exitCode == 0) {
        logInfo('$appId is ready.');
      } else {
        logInfo(
          'Warning: "$appId --version" exited with ${result.exitCode}; '
          'run it once manually to see the details.',
        );
      }
    } catch (e) {
      logInfo('Warning: could not start $appId: $e');
    }
  }

  /// Reverses [configureSdkRuntime] when the SDK is uninstalled.
  ///
  /// Leaving `JAVA_HOME` or `GOROOT` behind after the directory is gone is
  /// worse than not setting them at all: Gradle, Maven and `go` read the
  /// variable, find nothing, and fail with a message about a JDK or toolchain
  /// the user never chose. The PATH entry is dead weight in the same way.
  ///
  /// Only a real uninstall calls this. A version swap deletes the old
  /// directory with `deleteData: false` and wires the new one immediately
  /// after, so removing the variables there would break the new install.
  Future<void> cleanupSdkRuntime({
    required String appId,
    required String installPath,
    required void Function(String) logInfo,
  }) async {
    final config = RuntimeSdkConfig.forApp(appId, installPath);
    if (config == null) return;

    final pathService = _readPathService();
    for (final entry in config.envVars.entries) {
      await pathService.removeUserEnvVarValue(entry.key, entry.value);
      logInfo('Removed ${entry.key} from the environment.');
    }
    for (final dir in config.pathDirs) {
      await pathService.removeRawPathFromUserPath(dir);
      logInfo('Removed $dir from PATH.');
    }
  }

  /// On Windows, Bun ships `bun.exe` but not `bunx.exe`. `bunx` is the package
  /// runner that many scripts and wrappers invoke; create a copy (alias) so
  /// `bunx` works out of the box from the install directory.
  @visibleForTesting
  static Future<void> configureBunBinary({
    required String installPath,
    required bool isWindows,
    required void Function(String) logInfo,
  }) async {
    if (!isWindows) return;
    final bunExe = File(p.join(installPath, 'bun.exe'));
    final bunxExe = File(p.join(installPath, 'bunx.exe'));

    if (bunExe.existsSync() && !bunxExe.existsSync()) {
      logInfo('Creating bunx.exe alias in $installPath');
      try {
        await bunExe.copy(bunxExe.path);
      } catch (e) {
        logInfo('Warning: Could not create bunx.exe: $e');
      }
    }
  }

  /// Validates and configures the standard PHP bundle without Composer side effects.
  Future<void> configurePhpBundle(
    AppModel app,
    String installPath,
    String version,
    void Function(String) logInfo,
  ) async {
    final bundle = PhpRuntimeBundle.load(installPath);
    if (bundle == null) {
      throw const FormatException('Missing portable PHP manifest.');
    }
    await bundle.validateInstallation(version);
    await PhpCliInterpreter.ensure(bundle);
    for (final key in [
      'cli',
      'fpm',
      'extension_manager',
      'cli_binary',
      'fpm_binary',
    ]) {
      final result = await Process.run('chmod', ['755', bundle.pathFor(key)]);
      if (result.exitCode != 0) {
        throw FileSystemException(
          'Could not make PHP $key executable',
          bundle.pathFor(key),
        );
      }
    }
    await _tunePhpIni(
      File(bundle.pathFor('php_ini')),
      logInfo,
      preserveExtensionDir: true,
    );
    await configureIsolatedPhpFpm(app, phpPortFor(app.appId), logInfo);
    app.execFilePath = bundle.pathFor('fpm');
    app.cliFilePath = bundle.pathFor('cli');
  }

  Future<void> _configureRuntimes(
    AppModel app,
    String installPath,
    InstallationProgressCallback? onProgress,
    void Function(String) logInfo,
  ) async {
    if (app.appId == 'bun') {
      onProgress?.call(0.97, 'Configuring Bun...');
      await configureBunBinary(
        installPath: installPath,
        isWindows: Platform.isWindows,
        logInfo: logInfo,
      );
    }

    // Go, Flutter and the JDK ship SDK archives, not self-registering
    // binaries: they need environment wiring before any of their tools can be
    // found.
    if (RuntimeSdkConfig.forApp(app.appId, installPath) != null) {
      onProgress?.call(0.97, 'Configuring ${app.name}...');
      final pathService = _readPathService();
      await configureSdkRuntime(
        appId: app.appId,
        installPath: installPath,
        isWindows: Platform.isWindows,
        logInfo: logInfo,
        setEnvVar: pathService.setUserEnvVar,
        addPathDir: pathService.addRawPathToUserPath,
      );
    }

    if (app.groupName == 'php') {
      onProgress?.call(0.97, 'Configuring PHP...');
      final phpIniDev = File(p.join(installPath, 'php.ini-development'));
      final phpIni = File(p.join(installPath, 'php.ini'));

      if (phpIniDev.existsSync() && !phpIni.existsSync()) {
        logInfo('Copying php.ini-development to php.ini...');
        await phpIniDev.copy(phpIni.path);
        logInfo('Successfully created php.ini');
        await _tunePhpIni(phpIni, logInfo);
        await _enableDefaultExtensions(phpIni, installPath, logInfo);
      }

      // Install Composer if not already installed
      onProgress?.call(0.98, 'Installing Composer...');
      await _installComposer(logInfo);
    }
  }

  Future<void> _configureStorages(
    AppModel app,
    String installPath,
    InstallationProgressCallback? onProgress,
    void Function(String) logInfo,
  ) async {
    if (app.appId == 'mongodb') {
      onProgress?.call(0.97, 'Configuring MongoDB...');
      await _configureMongodb(app, installPath, logInfo);
    }

    if (app.appId == 'rustfs') {
      onProgress?.call(0.97, 'Configuring RustFS...');
      await _configureRustFS(app, installPath, logInfo);
    }
  }

  Future<void> _configureServices(
    AppModel app,
    String installPath,
    InstallationProgressCallback? onProgress,
    void Function(String) logInfo,
  ) async {
    if (isWebserverApp(app)) {
      onProgress?.call(0.97, 'Configuring web server...');
      await _configureWebserver(app, installPath, logInfo);
    }

    if (app.appId == 'meilisearch') {
      onProgress?.call(0.97, 'Configuring Meilisearch...');
      await _configureMeilisearch(installPath, logInfo);
    }

    if (app.appId == 'elasticsearch') {
      onProgress?.call(0.97, 'Configuring Elasticsearch...');
      await _configureElasticsearch(installPath, logInfo);
    }

    if (app.appId == 'phpMyAdmin') {
      onProgress?.call(0.97, 'Configuring phpMyAdmin...');
      await _configurePhpMyAdmin(installPath, logInfo);
    }

    if (app.appId == 'pyenv') {
      onProgress?.call(0.97, 'Configuring pyenv...');
      await _configurePyenv(installPath, logInfo);
    }
  }

  /// Decoding and writing an archive is pure CPU and file work over the whole
  /// payload: thousands to tens of thousands of entries, and up to a couple of
  /// gigabytes of data. Running it on the UI isolate freezes the window for
  /// the longest step of an install, so it runs in a background isolate.
  ///
  /// Only the small summary crosses back; emitting one log line per entry
  /// would send tens of thousands of strings out and trigger as many rebuilds.
  Future<({int fileCount, int directoryCount, List<String> skippedEntries})>
  _extractArchiveInBackground(String archivePath, String targetPath) {
    return Isolate.run(
      () => extractArchiveToDirectory(archivePath, targetPath),
    );
  }

  /// Extracts a ZIP archive into [targetPath].
  ///
  /// Top-level and isolate-safe (no Flutter/Dart-UI dependencies) so it can
  /// run via [Isolate.run]. Unsafe entries are skipped rather than aborting
  /// the install, matching the previous behaviour.
  @visibleForTesting
  static ({int fileCount, int directoryCount, List<String> skippedEntries})
  extractZipToDirectory(List<int> bytes, String targetPath) {
    var fileCount = 0;
    var directoryCount = 0;
    final skipped = <String>[];
    final archive = ZipDecoder().decodeBytes(bytes);
    final canonicalTarget = p.canonicalize(targetPath);
    final targetPrefix = canonicalTarget.endsWith(p.separator)
        ? canonicalTarget
        : '$canonicalTarget${p.separator}';
    for (final file in archive) {
      final filename = file.name;
      // Path traversal protection: reject absolute paths and ".." segments.
      final parts = p.split(filename);
      if (p.isAbsolute(filename) || parts.contains('..')) {
        skipped.add(filename);
        continue;
      }
      final destPath = p.canonicalize(p.join(targetPath, filename));
      if (destPath != canonicalTarget && !destPath.startsWith(targetPrefix)) {
        skipped.add(filename);
        continue;
      }
      if (file.isFile) {
        final data = file.content as List<int>;
        final f = File(destPath);
        f.createSync(recursive: true);
        f.writeAsBytesSync(data);
        fileCount++;
      } else {
        Directory(destPath).createSync(recursive: true);
        directoryCount++;
      }
    }
    return (
      fileCount: fileCount,
      directoryCount: directoryCount,
      skippedEntries: skipped,
    );
  }

  /// Extracts the ZIP or tar archive at [archivePath] into [targetPath].
  ///
  /// The archive stays on disk and entries are streamed out of it, so a
  /// multi-gigabyte payload (a Flutter SDK is ~1.9 GB zipped) costs a file
  /// handle and a per-entry buffer instead of being inflated into memory.
  /// Compressed archives are decoded through `archive`'s lazy decoders, so
  /// `.tar.xz`, `.tar.gz` and `.tar.bz2` work without the system `tar`
  /// binary being installed.
  ///
  /// Entries that would escape [targetPath] are skipped and reported rather
  /// than aborting the install, matching [extractZipToDirectory].
  @visibleForTesting
  static Future<
    ({int fileCount, int directoryCount, List<String> skippedEntries})
  >
  extractArchiveToDirectory(String archivePath, String targetPath) async {
    final canonicalTarget = p.canonicalize(targetPath);
    final targetPrefix = canonicalTarget.endsWith(p.separator)
        ? canonicalTarget
        : '$canonicalTarget${p.separator}';
    var fileCount = 0;
    var directoryCount = 0;
    final skipped = <String>[];

    Directory(targetPath).createSync(recursive: true);

    // `extractFileToDisk` no longer calls `callback` for an entry it refuses
    // (archive 4.7), so the refused names cannot be counted from the write
    // pass anymore. A zip's index lists every entry cheaply, so the names
    // that resolution would put outside the target are collected from it
    // first; tar keeps whatever the writer reports, which is nothing.
    final refused = _zipEntriesOutsideTarget(
      archivePath,
      targetPath,
      canonicalTarget,
      targetPrefix,
    );

    await extractFileToDisk(
      archivePath,
      targetPath,
      callback: (file) {
        if (file.isFile) {
          fileCount++;
        } else {
          directoryCount++;
        }
      },
    );

    skipped.addAll(refused);

    return (
      fileCount: fileCount,
      directoryCount: directoryCount,
      skippedEntries: skipped,
    );
  }

  /// Zip entries whose paths resolve outside the target directory.
  ///
  /// Reads only the archive's index, so a multi-gigabyte payload costs a file
  /// handle rather than an inflation. Returns nothing for a non-zip archive or
  /// an index that cannot be read: extraction itself still refuses those
  /// entries, only the report would lose them.
  static Set<String> _zipEntriesOutsideTarget(
    String archivePath,
    String targetPath,
    String canonicalTarget,
    String targetPrefix,
  ) {
    RandomAccessFile? raf;
    try {
      raf = File(archivePath).openSync();
      final header = raf.readSync(CodecsRecognizer.headerBytes);
      if (CodecsRecognizer.recognize(header) != ArchiveFormat.zip) {
        return const {};
      }
    } catch (_) {
      return const {};
    } finally {
      raf?.closeSync();
    }

    final input = InputFileStream(archivePath);
    try {
      final archive = ZipDecoder().decodeStream(input);
      return {
        for (final file in archive)
          if (!_isWithinTarget(
            file.name,
            targetPath,
            canonicalTarget,
            targetPrefix,
          ))
            file.name,
      };
    } catch (_) {
      return const {};
    } finally {
      input.closeSync();
    }
  }

  static bool _isWithinTarget(
    String name,
    String targetPath,
    String canonicalTarget,
    String targetPrefix,
  ) {
    final parts = p.split(name);
    if (p.isAbsolute(name) || parts.contains('..')) return false;
    final destination = p.canonicalize(p.join(targetPath, name));
    return destination == canonicalTarget ||
        destination.startsWith(targetPrefix);
  }

  Future<void> _flattenDirectory(
    String targetPath,
    Function(String) logInfo,
  ) async {
    final dir = Directory(targetPath);
    if (!dir.existsSync()) return;

    final entities = await dir.list().toList();

    // Check if there is only 1 entity and it's a directory
    if (entities.length == 1 && entities.first is Directory) {
      final subDir = entities.first as Directory;
      logInfo(
        'Detected nested directory: ${p.basename(subDir.path)}. Flattening...',
      );

      final subEntities = await subDir.list().toList();

      for (final entity in subEntities) {
        final newPath = p.join(targetPath, p.basename(entity.path));
        try {
          await entity.rename(newPath);
        } catch (e) {
          logInfo('Warning: Could not move ${entity.path}: $e');
        }
      }

      // Delete the now empty nested directory
      await subDir.delete();
      logInfo('Flattening completed.');
    }
  }

  @visibleForTesting
  Future<Map<String, String?>> detectFiles(
    String installPath,
    String? execName,
    String? cliName,
    Function(String) logInfo, {
    Future<ProcessResult> Function(String, List<String>)? runProcess,
    bool? isLinuxOverride,
  }) => _detectFiles(
    installPath,
    execName,
    cliName,
    logInfo,
    runProcess: runProcess,
    isLinuxOverride: isLinuxOverride,
  );

  /// Whether [candidate] should replace the already-detected [current].
  ///
  /// A recursive scan returns entries in filesystem order, which for an SDK
  /// archive is not the order you want: Flutter ships `bin/dart` (the launcher
  /// that bootstraps the SDK) next to `bin/cache/dart-sdk/bin/dart` (the
  /// binary it manages). Registering the nested copy would point every shim at
  /// a file the launcher itself owns. The shallowest match wins; ties keep the
  /// first entry found.
  @visibleForTesting
  static bool isPreferredCandidate(
    String candidate,
    String current,
    String installPath,
  ) {
    int depth(String path) =>
        p.split(p.relative(path, from: installPath)).length;
    return depth(candidate) < depth(current);
  }

  /// Detects the executable and CLI paths inside [installPath].
  Future<Map<String, String?>> _detectFiles(
    String installPath,
    String? execName,
    String? cliName,
    Function(String) logInfo, {
    Future<ProcessResult> Function(String, List<String>)? runProcess,
    bool? isLinuxOverride,
  }) async {
    final result = <String, String?>{'exec': null, 'cli': null};

    if (execName == null && cliName == null) return result;

    final dir = Directory(installPath);
    if (!dir.existsSync()) return result;

    try {
      final bundle = RuntimeBundleManifest.load(installPath);
      final handledByBundle = <String>{};
      if (bundle != null) {
        for (final entry in {'exec': execName, 'cli': cliName}.entries) {
          final name = entry.value;
          if (name != null && bundle.declaresLauncher(name)) {
            handledByBundle.add(entry.key);
            final path = bundle.launcherPath(name);
            if (File(path).existsSync()) {
              result[entry.key] = path;
              logInfo('Detected ${entry.key}: $path');
            }
          }
        }
      }

      final needExec =
          execName != null &&
          result['exec'] == null &&
          !handledByBundle.contains('exec');
      final needCli =
          cliName != null &&
          result['cli'] == null &&
          !handledByBundle.contains('cli');

      if (needExec || needCli) {
        await for (final entity in dir.list(recursive: true)) {
          if (entity is File || entity is Link) {
            if (bundle != null &&
                p
                    .split(p.relative(entity.path, from: installPath))
                    .contains('libexec')) {
              continue;
            }
            final filename = p.basename(entity.path);

            if (needExec &&
                filename == execName &&
                (result['exec'] == null ||
                    isPreferredCandidate(
                      entity.path,
                      result['exec']!,
                      installPath,
                    ))) {
              result['exec'] = entity.path;
              logInfo('Detected executable: ${entity.path}');
            }

            if (needCli &&
                filename == cliName &&
                (result['cli'] == null ||
                    isPreferredCandidate(
                      entity.path,
                      result['cli']!,
                      installPath,
                    ))) {
              result['cli'] = entity.path;
              logInfo('Detected CLI: ${entity.path}');
            }
          }
        }
      }

      final isLinux = isLinuxOverride ?? Platform.isLinux;
      if (isLinux) {
        final pathsToChmod = <String>{
          if (result['exec'] != null) result['exec']!,
          if (result['cli'] != null) result['cli']!,
        };
        for (final path in pathsToChmod) {
          await ensureLinuxExecutablePermissions(
            path,
            runProcess: runProcess,
            logInfo: logInfo,
            isLinuxOverride: isLinux,
          );
        }
      }
    } catch (e) {
      logInfo('Error during file detection: $e');
    }

    return result;
  }

  Future<void> _tunePhpIni(
    File phpIni,
    Function(String) logInfo, {
    bool preserveExtensionDir = false,
  }) async {
    if (!phpIni.existsSync()) return;

    logInfo('Tuning php.ini for better performance...');
    String content = await phpIni.readAsString();

    // Extract cacert.pem from assets to a stable location
    final certsDir = Directory(AppConfig.certsDir);
    if (!certsDir.existsSync()) {
      certsDir.createSync(recursive: true);
    }
    final cacertPath = p.join(AppConfig.certsDir, 'cacert.pem');
    try {
      final cacertData = await rootBundle.load('assets/data/cacert.pem');
      await File(cacertPath).writeAsBytes(cacertData.buffer.asUint8List());
      logInfo('Extracted cacert.pem to $cacertPath');
    } catch (e) {
      logInfo('Warning: Could not extract cacert.pem: $e');
    }

    // Use forward slashes for php.ini paths (Windows accepts both)
    final cacertPathNormalized = cacertPath.replaceAll(r'\', '/');

    final Map<String, String> replacements = {
      r'^;?\s*max_execution_time\s*=.*': 'max_execution_time = 1800',
      r'^;?\s*max_input_time\s*=.*': 'max_input_time = 3600',
      r'^;?\s*memory_limit\s*=.*': 'memory_limit = 2G',
      r'^;?\s*post_max_size\s*=.*': 'post_max_size = 2G',
      r'^;?\s*upload_max_filesize\s*=.*': 'upload_max_filesize = 512M',
      if (!preserveExtensionDir)
        r'^;?\s*extension_dir\s*=\s*"ext"': 'extension_dir = "ext"',
      r'^;?\s*realpath_cache_size\s*=.*': 'realpath_cache_size = 4096k',
      r'^;?\s*realpath_cache_ttl\s*=.*': 'realpath_cache_ttl = 600',
      r'^;?\s*openssl\.cafile\s*=.*':
          'openssl.cafile = "$cacertPathNormalized"',
    };

    for (final entry in replacements.entries) {
      final regExp = RegExp(entry.key, multiLine: true, caseSensitive: false);
      if (regExp.hasMatch(content)) {
        content = content.replaceFirst(regExp, entry.value);
      } else {
        // If not found, append it at the end
        content += '\n${entry.value}';
      }
    }

    await phpIni.writeAsString(content);
    logInfo('php.ini tuning completed.');
  }

  Future<void> _enableDefaultExtensions(
    File phpIni,
    String installPath,
    Function(String) logInfo,
  ) async {
    logInfo('Enabling default extensions (curl, mbstring, pdo, etc.)...');
    String content = await phpIni.readAsString();

    final extensions = [
      'curl',
      'fileinfo',
      'mbstring',
      'pdo_mysql',
      'pdo_sqlite',
      'sqlite3',
      'zip',
      'mysqli',
      'openssl',
    ];

    for (final ext in extensions) {
      // On Windows extensions use .dll; on Linux/BSD they use .so
      final isDll = Platform.isWindows;
      final extFile = isDll ? 'php_$ext.dll' : 'php_$ext.so';
      final extPath = p.join(installPath, 'ext', extFile);

      // Verify the extension file exists before enabling
      if (!File(extPath).existsSync()) {
        logInfo('Skipping $ext: extension file not found at $extPath');
        continue;
      }

      final newLine = 'extension="$extPath"';

      // 1. Remove ANY existing lines for this extension
      final searchRegex = RegExp(
        r'^;?\s*(?:extension|zend_extension)\s*=\s*"?\s*(?:[^"\r\n]*?[\\/])?(?:php_)?' +
            RegExp.escape(ext) +
            r'(?:\.d?ll|\.so)?"?\s*$\r?\n?',
        multiLine: true,
        caseSensitive: false,
      );
      content = content.replaceAll(searchRegex, '');

      // 2. Insert after opcache or append
      final opcacheRegex = RegExp(
        r'^;?\s*zend_extension\s*=\s*"?\s*opcache(?:\.d?ll|\.so)?"?\s*$',
        multiLine: true,
        caseSensitive: false,
      );

      if (opcacheRegex.hasMatch(content)) {
        content = content.replaceFirstMapped(
          opcacheRegex,
          (match) => '${match.group(0)}\n$newLine',
        );
      } else {
        content += '\n$newLine';
      }
    }

    await phpIni.writeAsString(content);
    logInfo('Default extensions enabled successfully.');
  }

  Future<void> _initializeDatabase(
    AppModel app,
    String version,
    String installPath,
    Function(String) logInfo,
  ) async {
    logInfo('Initializing database system tables...');
    final dataDir = Directory(
      p.join(AppConfig.dataDir, '${app.appId}-$version'),
    );
    if (dataDir.existsSync() && dataDir.listSync().isNotEmpty) {
      logInfo(
        'Data directory already contains data, skipping initialization to '
        'avoid overwriting it: ${dataDir.path}',
      );
      return;
    }
    if (!dataDir.existsSync()) {
      await dataDir.create(recursive: true);
    }

    final binDir = Directory(p.join(installPath, 'bin'));
    if (!binDir.existsSync()) {
      throw Exception(
        'Database bin directory not found at $binDir; cannot initialize.',
      );
    }

    String? initExec;
    List<String> args = [];

    if (app.appId.contains('mysql')) {
      initExec = resolveDbTool(installPath, 'mysqld');
      args = [
        '--initialize-insecure',
        if (Platform.isWindows) '--console',
        '--datadir=${dataDir.path}',
      ];
    } else if (app.appId.contains('mariadb')) {
      // MariaDB uses mysql_install_db or mariadb-install-db
      final mdbInstall = File(resolveDbTool(installPath, 'mariadb-install-db'));
      final mysqlInstall = File(resolveDbTool(installPath, 'mysql_install_db'));

      if (mdbInstall.existsSync()) {
        initExec = mdbInstall.path;
      } else if (mysqlInstall.existsSync()) {
        initExec = mysqlInstall.path;
      }
      args = [
        '--datadir=${dataDir.path}',
        if (Platform.isLinux) '--basedir=$installPath',
      ];
    }

    if (initExec != null && File(initExec).existsSync()) {
      logInfo('Running: $initExec ${args.join(' ')}');
      try {
        final result = await Process.run(initExec, args);
        if (result.exitCode == 0) {
          logInfo('Database initialized successfully.');
        } else {
          // A non-zero init exit means the data directory is NOT initialized.
          // Surface this as a failure rather than letting install() report
          // success — otherwise the app is marked "installed" but the engine
          // can never start (empty/corrupt data dir) with a cryptic later error
          // and no record that init failed.
          logInfo('Initialization returned non-zero code: ${result.exitCode}');
          logInfo('Output: ${result.stdout}');
          logInfo('Error: ${result.stderr}');
          throw Exception(
            'Database initialization failed (exit code ${result.exitCode}): '
            '${result.stderr}',
          );
        }
      } catch (e) {
        // Re-throw the Exception we just built; for any other Process error,
        // wrap it so the install surfaces a clear failure rather than
        // silently leaving an uninitialized data directory.
        logInfo('Error during database initialization: $e');
        if (e is Exception) {
          rethrow;
        }
        throw Exception('Database initialization failed: $e');
      }
    } else {
      // No init executable means we cannot set up a working data dir — fail
      // loudly instead of marking the engine installed-but-broken.
      throw Exception(
        'Database initialization executable not found in $binDir',
      );
    }
  }

  /// Sets Linux capability CAP_NET_BIND_SERVICE for webserver binaries
  /// to allow binding privileged ports (< 1024) without root.
  @visibleForTesting
  Future<void> setLinuxCapabilityForWebserver(
    String executablePath,
    Function(String) logInfo, {
    Future<ProcessResult> Function(String executable, List<String> arguments)?
    runProcess,
    bool? isLinuxOverride,
  }) async {
    final isLinux = isLinuxOverride ?? Platform.isLinux;
    if (!isLinux) return;

    final isInsideAppsDir =
        p.isWithin(AppConfig.appsDir, executablePath) ||
        p.equals(AppConfig.appsDir, executablePath);

    if (!isInsideAppsDir) {
      logInfo(
        'Warning: Executable path $executablePath is outside ${AppConfig.appsDir}, skipping capability setup for security',
      );
      return;
    }

    final execFile = File(executablePath);
    if (!execFile.existsSync()) {
      logInfo(
        'Warning: Executable not found at $executablePath, skipping capability setup',
      );
      return;
    }

    logInfo(
      'Setting CAP_NET_BIND_SERVICE capability for ${p.basename(executablePath)}...',
    );

    final runner = runProcess ?? Process.run;

    try {
      // First, try with sudo (most common)
      final result = await runner('sudo', [
        'setcap',
        'cap_net_bind_service=+ep',
        executablePath,
      ]);

      if (result.exitCode == 0) {
        logInfo(
          'Successfully set capability for ${p.basename(executablePath)}',
        );
        return;
      }

      // If sudo failed, try pkexec as fallback
      logInfo('Sudo failed, trying pkexec...');
      final pkexecResult = await runner('pkexec', [
        'setcap',
        'cap_net_bind_service=+ep',
        executablePath,
      ]);

      if (pkexecResult.exitCode == 0) {
        logInfo(
          'Successfully set capability via pkexec for ${p.basename(executablePath)}',
        );
      } else {
        logInfo(
          'Warning: Could not set capability. You may need to run manually:',
        );
        logInfo('  sudo setcap cap_net_bind_service=+ep $executablePath');
        logInfo(
          'Or configure the webserver to use ports >= 1024 instead of 80/443',
        );
      }
    } catch (e) {
      logInfo('Warning: Could not set capability: $e');
      logInfo(
        'To fix manually, run: sudo setcap cap_net_bind_service=+ep $executablePath',
      );
    }
  }

  Future<void> _setLinuxCapabilityForWebserver(
    String executablePath,
    Function(String) logInfo,
  ) => setLinuxCapabilityForWebserver(executablePath, logInfo);

  Future<void> _configureWebserver(
    AppModel app,
    String installPath,
    Function(String) logInfo,
  ) async {
    final wwwDir = Directory(AppConfig.webserverRoot);
    if (!wwwDir.existsSync()) {
      logInfo('Creating webserver root directory: ${wwwDir.path}');
      await wwwDir.create(recursive: true);
    }

    // Create vhosts directories
    final nginxVhosts = Directory(p.join(AppConfig.vhostsDir, 'nginx'));
    if (!nginxVhosts.existsSync()) {
      logInfo('Creating Nginx vhosts directory: ${nginxVhosts.path}');
      await nginxVhosts.create(recursive: true);
    }
    final apacheVhosts = Directory(p.join(AppConfig.vhostsDir, 'apache'));
    if (!apacheVhosts.existsSync()) {
      logInfo('Creating Apache vhosts directory: ${apacheVhosts.path}');
      await apacheVhosts.create(recursive: true);
    }

    final caddyVhosts = Directory(p.join(AppConfig.vhostsDir, 'caddy'));
    final caddyIntegrations = Directory(
      p.join(caddyVhosts.path, 'integrations'),
    );
    for (final dir in [caddyVhosts, caddyIntegrations]) {
      if (!dir.existsSync()) {
        logInfo('Creating Caddy directory: ${dir.path}');
        await dir.create(recursive: true);
      }
    }

    final logsDir = Directory(AppConfig.logsDir);
    final localhostLogs = Directory(p.join(AppConfig.logsDir, 'localhost'));
    for (final dir in [logsDir, localhostLogs]) {
      if (!dir.existsSync()) await dir.create(recursive: true);
    }

    // Add default index.html
    final indexHtml = File(p.join(wwwDir.path, 'index.html'));
    await indexHtml.writeAsString('''<!DOCTYPE html>
<html>
<head>
    <title>Welcome to $appDisplayName</title>
    <style>
        body { font-family: sans-serif; display: flex; align-items: center; justify-content: center; height: 100vh; margin: 0; background: #f4f7f6; color: #333; }
        .container { text-align: center; padding: 40px; background: white; border-radius: 12px; shadow: 0 4px 20px rgba(0,0,0,0.08); }
        h1 { color: #007bff; }
        code { background: #f4f7f6; padding: 2px 4px; border-radius: 4px; }
    </style>
</head>
<body>
    <div class="container">
        <h1>Welcome to $appDisplayName Web Server</h1>
        <p>Web server: <code>${app.name}</code></p>
        <p>Root directory: <code>${wwwDir.path}</code></p>
    </div>
</body>
</html>''');

    final webRoot = AppConfig.webserverRoot.replaceAll('\\', '/');

    final ssl = _readSslService();
    final isSslInstalled = ssl.isInstalled;
    // Unlike the PostgreSQL branch, a failed read here propagates: a webserver
    // configured from a guessed LAN policy is worse than a failed install.
    final allowLanAccess = await _allowLanAccess?.call() ?? false;
    final bindAddress = WebserverBindPolicy.address(
      allowLanAccess: allowLanAccess,
    );

    if (isSslInstalled) {
      await ssl.generateSiteCert('localhost');
    }

    if (app.appId.contains('nginx')) {
      final confDir = Directory(p.join(installPath, 'conf'));
      if (!confDir.existsSync()) {
        await confDir.create(recursive: true);
      }
      final logsDir = Directory(p.join(installPath, 'logs'));
      if (!logsDir.existsSync()) {
        await logsDir.create(recursive: true);
      }
      final tempDir = Directory(p.join(installPath, 'temp'));
      if (!tempDir.existsSync()) {
        await tempDir.create(recursive: true);
      }
      final mimeFile = File(p.join(confDir.path, 'mime.types'));
      if (!mimeFile.existsSync()) {
        await mimeFile.writeAsString(NginxConfigBuilder.defaultMimeTypes());
      }
      final fastcgiParamsFile = File(p.join(confDir.path, 'fastcgi_params'));
      if (!fastcgiParamsFile.existsSync()) {
        await fastcgiParamsFile.writeAsString(
          NginxConfigBuilder.defaultFastcgiParams(),
        );
      }

      final confFile = File(p.join(installPath, 'conf', 'nginx.conf'));
      logInfo('Generating fresh Nginx configuration...');

      final certPath = ssl.getSiteCertPath('localhost');
      final keyPath = ssl.getSiteKeyPath('localhost');

      final phpPort = _resolveDefaultPhpPort();

      final nginxConfig = NginxConfigBuilder.buildMainConfig(
        webRoot: webRoot,
        vhostsGlob: p.join(AppConfig.vhostsDir, 'nginx', '*.conf'),
        integrationsGlob: p.join(
          AppConfig.vhostsDir,
          'nginx',
          'integrations',
          '*.conf',
        ),
        allowLanAccess: allowLanAccess,
        isSslInstalled: isSslInstalled,
        certPath: certPath,
        keyPath: keyPath,
        phpPort: phpPort,
      );

      await confFile.writeAsString(nginxConfig);
      logInfo('Nginx configuration generated successfully.');

      // Set Linux capability to bind privileged ports (80, 443)
      if (Platform.isLinux && app.execFilePath != null) {
        await _setLinuxCapabilityForWebserver(app.execFilePath!, logInfo);
      }
    } else if (app.appId.toLowerCase().contains('caddy')) {
      final caddyFile = File(p.join(installPath, 'Caddyfile'));
      final certPath = ssl.getSiteCertPath('localhost');
      final keyPath = ssl.getSiteKeyPath('localhost');
      final config = CaddyConfigBuilder.mainConfig(
        webRoot: webRoot,
        bindAddress: bindAddress,
        vhostsGlob: p.join(AppConfig.vhostsDir, 'caddy', '*.conf'),
        integrationsGlob: p.join(
          AppConfig.vhostsDir,
          'caddy',
          'integrations',
          '*.conf',
        ),
        localhostAccessLogPath: p.join(
          AppConfig.logsDir,
          'localhost',
          'caddy_access.log',
        ),
        runtimeErrorLogPath: p.join(AppConfig.logsDir, 'caddy_error.log'),
        certPath: isSslInstalled ? certPath : null,
        keyPath: isSslInstalled ? keyPath : null,
        phpPort: _resolveDefaultPhpPort(),
      );
      await caddyFile.writeAsString(config);
      logInfo('Caddyfile generated successfully.');

      // Set Linux capability to bind privileged ports (80, 443)
      if (Platform.isLinux && app.execFilePath != null) {
        await _setLinuxCapabilityForWebserver(app.execFilePath!, logInfo);
      }
    } else if (app.appId.contains('apache')) {
      final isBundle =
          RuntimeBundleManifest.load(installPath)?.runtime == 'apache';
      if (isBundle) {
        final certPath = isSslInstalled
            ? ssl.getSiteCertPath('localhost')
            : null;
        final keyPath = isSslInstalled ? ssl.getSiteKeyPath('localhost') : null;
        await configureApacheBundle(
          app,
          installPath,
          logInfo,
          allowLanAccess: allowLanAccess,
          isSslInstalled: isSslInstalled,
          certPath: certPath,
          keyPath: keyPath,
        );
      } else {
        // Apache Lounge zips often contain an 'Apache24' subfolder
        String apacheRoot = installPath;
        File confFile = File(p.join(installPath, 'conf', 'httpd.conf'));

        if (!confFile.existsSync()) {
          final nestedConf = File(
            p.join(installPath, 'Apache24', 'conf', 'httpd.conf'),
          );
          if (nestedConf.existsSync()) {
            confFile = nestedConf;
            apacheRoot = p.join(installPath, 'Apache24');
          }
        }

        if (confFile.existsSync()) {
          logInfo('Configuring Apache paths in ${confFile.path}...');
          final content = await confFile.readAsString();

          final certPath = isSslInstalled
              ? ssl.getSiteCertPath('localhost')
              : null;
          final keyPath = isSslInstalled
              ? ssl.getSiteKeyPath('localhost')
              : null;

          final updatedContent = ApacheConfigBuilder.buildMainConfig(
            initialContent: content,
            serverRoot: apacheRoot,
            documentRoot: webRoot,
            vhostsGlob: p.join(AppConfig.vhostsDir, 'apache', '*.conf'),
            allowLanAccess: allowLanAccess,
            isSslInstalled: isSslInstalled,
            certPath: certPath,
            keyPath: keyPath,
          );

          await confFile.writeAsString(updatedContent);
          logInfo(
            'Apache configuration updated (SRVROOT, DocumentRoot, Permissions, SSL).',
          );
        } else {
          logInfo('Warning: Could not find Apache httpd.conf to configure.');
        }

        // Set Linux capability to bind privileged ports (80, 443)
        if (Platform.isLinux && app.execFilePath != null) {
          await _setLinuxCapabilityForWebserver(app.execFilePath!, logInfo);
        }
      }
    }
  }

  Future<void> _configureMongodb(
    AppModel app,
    String installPath,
    Function(String) logInfo,
  ) async {
    final binDir = Directory(p.join(installPath, 'bin'));
    final binExists = binDir.existsSync();
    final baseDir = binExists ? binDir.path : installPath;

    // 1. Create data directory
    final dataDir = Directory(p.join(installPath, 'data'));
    if (!dataDir.existsSync()) {
      await dataDir.create(recursive: true);
      logInfo('Created MongoDB data directory at ${dataDir.path}');
    }

    // 2. Create default mongod.cfg
    final confFile = File(p.join(baseDir, 'mongod.cfg'));
    if (!confFile.existsSync()) {
      final dbPath = dataDir.path.replaceAll('\\', '/');
      final logPath = p.join(installPath, 'mongod.log').replaceAll('\\', '/');

      final configContent =
          '''
storage:
  dbPath: "$dbPath"

systemLog:
  destination: file
  logAppend: true
  path: "$logPath"

net:
  port: 27017
  bindIp: 127.0.0.1
security:
  authorization: enabled
''';
      await confFile.writeAsString(configContent);
      logInfo('Created MongoDB configuration at ${confFile.path}');
    }
  }

  Future<void> reconfigureWebservers(
    List<AppModel> allApps,
    Function(String) logInfo,
  ) async {
    final webServers = allApps
        .where((app) => app.isInstalled && isWebserverApp(app))
        .toList();

    for (final ws in webServers) {
      if (ws.location != null) {
        logInfo('Reconfiguring ${ws.name} at ${ws.location}...');
        await _configureWebserver(ws, ws.location!, logInfo);
      }
    }
  }

  /// Fault-injection hooks for data carry-over. Tests set these to exercise
  /// failure paths that are impractical to trigger for real (cross-volume
  /// renames, a full disk mid-copy). Always null in production.
  @visibleForTesting
  static void Function()? debugRenameFailure;

  @visibleForTesting
  static void Function()? debugCopyFailure;

  /// Recursively deletes [directory], retrying on Windows "Access is denied
  /// (errno 5)" with a short backoff. Even after a process tree is killed,
  /// Windows can hold a DLL/file handle for a few hundred ms; a single
  /// `delete(recursive: true)` then fails and aborts an entire version swap.
  /// Retrying lets the OS release the lingering handle instead of surfacing
  /// a hard failure to the user.
  ///
  /// Only Access Denied is retried — other errors (disk full, path not found,
  /// permission policy) are surfaced immediately since retrying won't help.
  ///
  /// [attemptDelete] is overridable purely for tests; production leaves it null
  /// and the real `Directory.delete(recursive: true)` is used.
  Future<void> _deleteRecursiveWithRetries(
    Directory directory, {
    int maxAttempts = 5,
    Duration delayBetweenAttempts = const Duration(milliseconds: 300),
    Future<void> Function(Directory)? attemptDelete,
  }) async {
    final deleter = attemptDelete ?? (d) => d.delete(recursive: true);

    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        await deleter(directory);
        return;
      } catch (e) {
        if (attempt == maxAttempts || !_isAccessDenied(e)) rethrow;
        _logger.warning(
          'Delete attempt $attempt/$maxAttempts for ${directory.path} failed '
          'with Access Denied (errno 5); retrying in '
          '${delayBetweenAttempts.inMilliseconds}ms. ($e)',
        );
        await Future<void>.delayed(delayBetweenAttempts);
      }
    }
  }

  /// True when [error] represents a Windows Access Denied (errno 5) on delete.
  /// We match both [PathAccessException] (thrown by `Directory.delete`) and a
  /// raw [FileSystemException] carrying the OS errno, since the surface type
  /// can vary across Dart SDK patch levels.
  bool _isAccessDenied(Object error) {
    int? errno;
    String message = '';
    OSError? osError;
    if (error is PathAccessException) {
      osError = error.osError;
      errno = osError?.errorCode;
      message = error.message;
    } else if (error is FileSystemException) {
      osError = error.osError;
      errno = osError?.errorCode;
      message = error.message;
    }
    if (errno == 5) return true;
    final m = message.toLowerCase();
    return m.contains('access is denied') || m.contains('access denied');
  }

  /// Test seam for [_deleteRecursiveWithRetries]. Lets a test inject the
  /// actual delete behavior (to simulate a transient lock that releases after
  /// one failure) without touching the real filesystem inside the retry loop.
  @visibleForTesting
  Future<void> deleteDirectoryWithRetriesForTest(
    Directory directory, {
    required Future<void> Function(Directory) attemptDelete,
    int maxAttempts = 5,
    Duration delayBetweenAttempts = const Duration(milliseconds: 300),
  }) => _deleteRecursiveWithRetries(
    directory,
    maxAttempts: maxAttempts,
    delayBetweenAttempts: delayBetweenAttempts,
    attemptDelete: attemptDelete,
  );

  /// True when [appId] keeps its data in a version-keyed directory
  /// (`<dataDir>/<appId>-<version>`) that must be carried across a version swap.
  static bool hasVersionedDataDir(String appId) =>
      appId.contains('mysql') ||
      appId.contains('mariadb') ||
      appId.contains('postgresql');

  /// Resolves the FastCGI port a PHP binary listens on.
  ///
  /// Only matches the exact `php<MAJOR><MINOR>` naming convention used by the
  /// app catalog (e.g. ``php82`` -> 9082). Anything else (``php8``, ``php8.2``,
  /// or an unknown appId) falls back to the safe default ``9000`` — never an
  /// arbitrary number extracted from the id with a greedy ``\d+`` match, which
  /// silently produced wrong ports for non-conforming ids.
  static int phpPortFor(String appId) {
    final match = RegExp(r'^php(\d)(\d)$').firstMatch(appId);
    if (match == null) return 9000;
    final major = int.tryParse(match.group(1)!);
    final minor = int.tryParse(match.group(2)!);
    if (major == null || minor == null) return 9000;
    final port = int.parse('90$major$minor');
    return (port >= 1024 && port <= 65535) ? port : 9000;
  }

  /// Resolves the PHP-FPM port of the default installed PHP app, or null if
  /// none is installed. Used by the webserver main config to wire localhost
  /// to the default PHP-FPM so https://localhost/*.php is served.
  int? _resolveDefaultPhpPort() {
    try {
      final apps = _readApps();
      if (apps == null) return null;
      final phpApps =
          apps.where((a) => a.isInstalled && a.groupName == 'php').toList()
            ..sort((a, b) {
              if (a.isDefault && !b.isDefault) return -1;
              if (!a.isDefault && b.isDefault) return 1;
              return b.appId.compareTo(a.appId);
            });
      final best = phpApps.firstOrNull;
      if (best == null) return null;
      final customPort = int.tryParse(best.extraInfo['port']?.toString() ?? '');
      if (customPort != null) return customPort;
      return AppInstallerService.phpPortFor(best.appId);
    } catch (_) {
      return null;
    }
  }

  /// Moves the version-keyed data directory from [oldVersion] to [newVersion]
  /// so an updated engine keeps the user's existing databases.
  ///
  /// Does nothing when the app has no versioned data dir, when the source is
  /// missing, or when a non-empty destination already exists. Returns true when
  /// data was carried over.
  Future<bool> carryOverDataDir(
    String appId,
    String? oldVersion,
    String newVersion,
    Function(String) logInfo,
  ) async {
    if (!hasVersionedDataDir(appId)) return false;
    if (oldVersion == null || oldVersion == newVersion) return false;

    final oldDataDir = Directory(
      p.join(AppConfig.dataDir, '$appId-$oldVersion'),
    );
    final newDataDir = Directory(
      p.join(AppConfig.dataDir, '$appId-$newVersion'),
    );

    // PostgreSQL stores its catalog version in the cluster, so a data dir built
    // by PG15 cannot be opened by PG16 (the new initdb already ran). Carrying it
    // over would leave the engine unable to start instead of losing data, which
    // is strictly worse for the user. Gate carry-over on the same major version:
    // read the old cluster's `PG_VERSION`, compare to the new binary's major.
    if (appId.contains('postgresql')) {
      final pgVersionFile = File(p.join(oldDataDir.path, 'PG_VERSION'));
      if (pgVersionFile.existsSync()) {
        final oldMajor = int.tryParse(
          (await pgVersionFile.readAsString()).trim(),
        );
        final newMajor = int.tryParse(newVersion.split('.').first);
        if (oldMajor != null && newMajor != null && oldMajor != newMajor) {
          logInfo(
            'PostgreSQL major version changed (PG$oldMajor -> PG$newMajor); '
            'not carrying the data directory. The old cluster at '
            '${oldDataDir.path} is left intact; initdb will create a fresh '
            'PG$newMajor cluster. Use pg_upgrade to migrate the data.',
          );
          return false;
        }
      }
    }

    if (!oldDataDir.existsSync() || oldDataDir.listSync().isEmpty) return false;
    if (newDataDir.existsSync() && newDataDir.listSync().isNotEmpty) {
      logInfo(
        'Data directory for $newVersion already exists, keeping it and leaving '
        '${oldDataDir.path} untouched.',
      );
      return false;
    }

    logInfo('Carrying over data: ${oldDataDir.path} -> ${newDataDir.path}');
    try {
      if (newDataDir.existsSync()) await newDataDir.delete();
      debugRenameFailure?.call();
      await oldDataDir.rename(newDataDir.path);
      logInfo('Data directory carried over to $newVersion.');
      return true;
    } catch (e) {
      // Cross-volume or locked file: fall back to copy, keeping the original
      // intact so a failure never destroys the user's data.
      logInfo('Rename failed ($e), falling back to copy...');
      try {
        await _copyDirectory(oldDataDir, newDataDir);
        logInfo(
          'Data copied to $newVersion. Original kept at ${oldDataDir.path}.',
        );
        return true;
      } catch (e2) {
        // A half-copied directory looks "already initialized" to the engine
        // setup, so the update would silently start on truncated data. Remove
        // it and let the caller abort; the original is still intact.
        logInfo('ERROR: Could not carry over data directory: $e2');
        if (newDataDir.existsSync()) {
          try {
            await newDataDir.delete(recursive: true);
            logInfo('Removed the incomplete copy at ${newDataDir.path}.');
          } catch (e3) {
            logInfo('ERROR: Could not remove the incomplete copy: $e3');
          }
        }
        rethrow;
      }
    }
  }

  /// Restores a data directory carried to [newVersion] after an update fails.
  ///
  /// If carry-over used rename, the new directory is moved back. If it used
  /// copy, the original still exists and only the temporary new copy is removed.
  Future<void> rollbackCarriedDataDir(
    String appId,
    String? oldVersion,
    String newVersion,
    Function(String) logInfo,
  ) async {
    if (!hasVersionedDataDir(appId)) return;
    if (oldVersion == null || oldVersion == newVersion) return;

    final oldDataDir = Directory(
      p.join(AppConfig.dataDir, '$appId-$oldVersion'),
    );
    final newDataDir = Directory(
      p.join(AppConfig.dataDir, '$appId-$newVersion'),
    );
    if (!newDataDir.existsSync()) return;

    if (oldDataDir.existsSync()) {
      logInfo('Removing copied data for failed update: ${newDataDir.path}');
      await newDataDir.delete(recursive: true);
      return;
    }

    logInfo(
      'Restoring data for $oldVersion after failed update: '
      '${newDataDir.path} -> ${oldDataDir.path}',
    );
    await newDataDir.rename(oldDataDir.path);
  }

  Future<void> _copyDirectory(Directory source, Directory destination) async {
    if (!destination.existsSync()) {
      await destination.create(recursive: true);
    }
    await for (final entity in source.list(followLinks: false)) {
      final newPath = p.join(destination.path, p.basename(entity.path));
      if (entity is Directory) {
        await _copyDirectory(entity, Directory(newPath));
      } else if (entity is File) {
        await entity.copy(newPath);
        debugCopyFailure?.call();
      }
    }
  }

  /// Removes the install directory at [path].
  ///
  /// Data directories (database clusters, search indexes, object storage) are
  /// only removed when [deleteData] is true. Pass false when replacing one
  /// version with another so the user's data survives the swap.
  Future<void> delete(
    String path,
    String appId,
    String? version, {
    bool deleteData = true,
  }) async {
    if (path.isEmpty) {
      return;
    }
    final directory = Directory(path);
    if (directory.existsSync()) {
      _logger.info('Deleting directory: $path');
      await _deleteRecursiveWithRetries(directory);
    }

    if (!deleteData) {
      _logger.info('Preserving data directories for $appId (version swap)');
      return;
    }

    // Delete data directory for databases
    if (version != null && hasVersionedDataDir(appId)) {
      final dataDir = Directory(p.join(AppConfig.dataDir, '$appId-$version'));
      if (dataDir.existsSync()) {
        _logger.info('Deleting data directory: ${dataDir.path}');
        await dataDir.delete(recursive: true);
      }
    }

    // Delete data directory for Meilisearch
    if (appId == 'meilisearch') {
      final dataDir = Directory(p.join(AppConfig.dataDir, 'meilisearch'));
      if (dataDir.existsSync()) {
        _logger.info('Deleting Meilisearch data directory: ${dataDir.path}');
        await dataDir.delete(recursive: true);
      }
    }

    // Delete data directory for RustFS
    if (appId == 'rustfs') {
      final dataDir = Directory(p.join(AppConfig.dataDir, 'rustfs'));
      if (dataDir.existsSync()) {
        _logger.info('Deleting RustFS data directory: ${dataDir.path}');
        await dataDir.delete(recursive: true);
      }
    }

    // Delete data directory for Elasticsearch
    if (appId == 'elasticsearch') {
      final dataDir = Directory(p.join(AppConfig.dataDir, 'elasticsearch'));
      if (dataDir.existsSync()) {
        _logger.info('Deleting Elasticsearch data directory: ${dataDir.path}');
        await dataDir.delete(recursive: true);
      }
    }

    // Delete MongoDB data directory
    if (appId == 'mongodb') {
      final dataDir = Directory(p.join(AppConfig.dataDir, 'mongodb'));
      if (dataDir.existsSync()) {
        _logger.info('Deleting MongoDB data directory: ${dataDir.path}');
        await dataDir.delete(recursive: true);
      }
    }

    // Clean up isolated data for Redis, PHP, and Apache
    if (appId == 'redis' || appId.contains('redis')) {
      final dataDir = Directory(p.join(AppConfig.dataDir, 'redis'));
      if (dataDir.existsSync()) {
        _logger.info('Deleting isolated Redis data: ${dataDir.path}');
        await dataDir.delete(recursive: true);
      }
    }
    if (appId.startsWith('php') || appId == 'php') {
      final phpDir = Directory(p.join(AppConfig.baseDir, 'php', appId));
      if (phpDir.existsSync()) {
        _logger.info('Deleting isolated PHP config: ${phpDir.path}');
        await phpDir.delete(recursive: true);
      }
    }
    if (appId == 'apache' || appId.contains('apache')) {
      final apacheVhosts = Directory(p.join(AppConfig.vhostsDir, 'apache'));
      if (apacheVhosts.existsSync()) {
        _logger.info('Deleting isolated Apache vhosts: ${apacheVhosts.path}');
        await apacheVhosts.delete(recursive: true);
      }
    }
    if (appId.contains('postgresql')) {
      final pgDataDir = Directory(
        p.join(AppConfig.dataDir, 'postgresql-$version'),
      );
      if (pgDataDir.existsSync() && pgDataDir.listSync().isNotEmpty) {
        _logger.info('Deleting isolated PostgreSQL data: ${pgDataDir.path}');
        await pgDataDir.delete(recursive: true);
      }
    }
  }

  /// Syncs inter-app configurations and reports whether a webserver config changed.
  /// Callers with an already running webserver can use the result to reload it.
  Future<bool> syncInterAppConfigs(
    AppModel currentApp,
    List<AppModel> allApps, {
    Function(String)? onLog,
  }) async {
    void log(String m) {
      _logger.info(m);
      onLog?.call(m);
    }

    final isPMA = currentApp.appId == 'phpMyAdmin';
    final isWebServer = isWebserverApp(currentApp);

    if (!isPMA && !isWebServer) return false;

    log('Syncing inter-app configurations for ${currentApp.name}...');

    // 1. Identify phpMyAdmin
    AppModel? phpMyAdmin;
    if (isPMA) {
      phpMyAdmin = currentApp;
    } else {
      phpMyAdmin = allApps
          .where((a) => a.appId == 'phpMyAdmin' && a.isInstalled)
          .firstOrNull;
    }

    if (phpMyAdmin == null) {
      log('phpMyAdmin not installed, skipping web server integration.');
      return false;
    }

    // 2. Identify Web Servers to update
    List<AppModel> webServers = [];
    if (isWebServer) {
      webServers = [currentApp];
    } else {
      webServers = allApps
          .where((app) => app.isInstalled && isWebserverApp(app))
          .toList();
    }

    if (webServers.isEmpty) {
      log('No installed web servers found to configure.');
      return false;
    }

    // 3. Find the best PHP version for FastCGI/Nginx (prefer isDefault)
    final phpApps = allApps
        .where((a) => a.isInstalled && a.groupName == 'php')
        .toList();

    // Sort so default is first, then newest
    phpApps.sort((a, b) {
      if (a.isDefault && !b.isDefault) return -1;
      if (!a.isDefault && b.isDefault) return 1;
      return b.appId.compareTo(a.appId);
    });

    final bestPhp = phpApps.firstOrNull;

    // Ensure extensions for PMA are enabled in the default PHP. This is an
    // optional convenience step: malformed php.ini or I/O errors must not block
    // mandatory webserver integration config generation or service startup.
    if (bestPhp != null && bestPhp.location != null) {
      final phpIni = File(p.join(bestPhp.location!, 'php.ini'));
      if (phpIni.existsSync()) {
        try {
          log(
            'Ensuring mysqli, mbstring, openssl are enabled in ${bestPhp.name}...',
          );
          await _enableDefaultExtensions(phpIni, bestPhp.location!, log);
        } catch (e) {
          log(
            'Warning: optional PHP extension preparation failed for '
            '${bestPhp.name}: $e',
          );
        }
      }
    }

    var configsChanged = false;
    for (final ws in webServers) {
      try {
        bool changed = false;
        if (ws.appId.contains('nginx')) {
          changed = await _configurePhpMyAdminInNginx(
            ws,
            phpMyAdmin,
            bestPhp,
            log,
          );
        } else if (ws.appId.contains('caddy')) {
          changed = await _configurePhpMyAdminInCaddy(
            ws,
            phpMyAdmin,
            bestPhp,
            log,
          );
        } else if (ws.appId.contains('apache')) {
          changed = await _configurePhpMyAdminInApache(ws, phpMyAdmin, log);
        }
        configsChanged = configsChanged || changed;
      } catch (e) {
        log('Error configuring ${ws.name}: $e');
      }
    }
    return configsChanged;
  }

  /// Avoid rewriting identical configs, which would cause needless restarts.
  Future<bool> _writeIntegrationConfig(File file, String config) async {
    if (await file.exists() && await file.readAsString() == config) {
      return false;
    }
    await file.writeAsString(config);
    return true;
  }

  Future<bool> _configurePhpMyAdminInNginx(
    AppModel nginx,
    AppModel pma,
    AppModel? php,
    Function(String) log,
  ) async {
    final wsPath = nginx.location;
    final pmaPath = pma.location;
    if (wsPath == null || pmaPath == null) return false;

    final nginxVhostsDir = Directory(
      p.join(AppConfig.vhostsDir, 'nginx', 'integrations'),
    );
    if (!nginxVhostsDir.existsSync()) {
      await nginxVhostsDir.create(recursive: true);
    }

    final pmaConfFile = File(p.join(nginxVhostsDir.path, 'phpmyadmin.conf'));

    // Determine PHP port
    String phpPort = '9000'; // Default
    if (php != null) {
      final customPort = php.extraInfo['port']?.toString() ?? '';
      if (customPort.isNotEmpty) {
        phpPort = customPort;
      } else {
        phpPort = AppInstallerService.phpPortFor(php.appId).toString();
      }
    }

    final pmaWebRoot = _resolvePmaWebRoot(pmaPath);
    final pmaPathUnix = pmaWebRoot.replaceAll('\\', '/');

    final pmaConfig = NginxConfigBuilder.buildPhpMyAdminConfig(
      rootDir: pmaPathUnix,
      phpPort: phpPort,
    );

    // Write the new integration before deleting the legacy file. If the target
    // is unreadable/unwritable (invalid UTF-8, directory, permission), keep the
    // legacy config intact so nginx still has a usable phpMyAdmin location.
    final changed = await _writeIntegrationConfig(pmaConfFile, pmaConfig);

    var removedLegacyConfig = false;
    final legacyConf = File(
      p.join(AppConfig.vhostsDir, 'nginx', 'phpmyadmin.conf'),
    );
    if (legacyConf.existsSync()) {
      await legacyConf.delete();
      removedLegacyConfig = true;
      log('Removed legacy phpmyadmin.conf from vhosts root');
    }

    if (changed) {
      log(
        'Created Nginx config for phpMyAdmin at ${pmaConfFile.path} (PHP Port: $phpPort)',
      );
    }
    return removedLegacyConfig || changed;
  }

  Future<bool> _configurePhpMyAdminInCaddy(
    AppModel caddy,
    AppModel pma,
    AppModel? php,
    Function(String) log,
  ) async {
    if (caddy.location == null || pma.location == null) return false;

    final integrationsDir = Directory(
      p.join(AppConfig.vhostsDir, 'caddy', 'integrations'),
    );
    if (!integrationsDir.existsSync()) {
      await integrationsDir.create(recursive: true);
    }

    var phpPort = 9000;
    if (php != null) {
      phpPort =
          int.tryParse(php.extraInfo['port']?.toString() ?? '') ??
          AppInstallerService.phpPortFor(php.appId);
    }

    final pmaRoot = _resolvePmaWebRoot(pma.location!);
    final config = CaddyConfigBuilder.phpMyAdminIntegration(
      rootDir: pmaRoot,
      phpPort: phpPort,
    );
    final configFile = File(p.join(integrationsDir.path, 'phpmyadmin.conf'));
    final changed = await _writeIntegrationConfig(configFile, config);
    if (changed) {
      log(
        'Created Caddy config for phpMyAdmin at ${configFile.path} '
        '(PHP Port: $phpPort)',
      );
    }
    return changed;
  }

  @visibleForTesting
  static String buildApachePmaConfig(
    String pmaPathUnix, {
    int phpPort = 9000,
  }) =>
      ApacheConfigBuilder.buildPhpMyAdminConfig(pmaPathUnix, phpPort: phpPort);

  Future<bool> _configurePhpMyAdminInApache(
    AppModel apache,
    AppModel pma,
    Function(String) log,
  ) async {
    final wsPath = apache.location;
    final pmaPath = pma.location;
    if (wsPath == null || pmaPath == null) return false;

    final apacheVhostsDir = Directory(p.join(AppConfig.vhostsDir, 'apache'));
    if (!apacheVhostsDir.existsSync()) {
      await apacheVhostsDir.create(recursive: true);
    }

    final pmaConfFile = File(p.join(apacheVhostsDir.path, 'phpmyadmin.conf'));
    final pmaWebRoot = _resolvePmaWebRoot(pmaPath);
    final pmaPathUnix = pmaWebRoot.replaceAll('\\', '/');

    final pmaConfig = buildApachePmaConfig(pmaPathUnix);

    final changed = await _writeIntegrationConfig(pmaConfFile, pmaConfig);
    if (changed) {
      log('Created Apache config for phpMyAdmin at ${pmaConfFile.path}');
    }
    return changed;
  }

  Future<void> _configurePhpMyAdmin(
    String installPath,
    Function(String) logInfo,
  ) async {
    logInfo('Configuring phpMyAdmin (config.inc.php)...');
    final sampleFile = File(p.join(installPath, 'config.sample.inc.php'));
    final configFile = File(p.join(installPath, 'config.inc.php'));

    if (sampleFile.existsSync() && !configFile.existsSync()) {
      logInfo('Creating config.inc.php from sample...');
      String content = await sampleFile.readAsString();

      // 1. Set Blowfish secret (required for cookies, must be 32 chars)
      final secret = _generateSecret(length: 24).substring(0, 32);
      content = content.replaceFirstMapped(
        RegExp(r"(\$cfg\['blowfish_secret'\]\s*=\s*').*?(';)"),
        (match) => "${match.group(1)}$secret${match.group(2)}",
      );

      // 2. Set default server to 127.0.0.1
      content = content.replaceFirstMapped(
        RegExp(r"(\$cfg\['Servers'\]\[\$i\]\['host'\]\s*=\s*').*?(';)"),
        (match) => "${match.group(1)}127.0.0.1${match.group(2)}",
      );

      // 3. Allow no password (useful for development)
      if (!content.contains('AllowNoPassword')) {
        content = content.replaceFirst(
          "['host'] = '127.0.0.1';",
          "['host'] = '127.0.0.1';\n\$cfg['Servers'][\$i]['AllowNoPassword'] = true;",
        );
      } else {
        content = content.replaceFirstMapped(
          RegExp(
            r"(\$cfg\['Servers'\]\[\$i\]\['AllowNoPassword'\]\s*=\s*).*?;",
          ),
          (match) => "${match.group(1)}true;",
        );
      }

      await configFile.writeAsString(content);
      logInfo('phpMyAdmin configuration completed.');
    }
  }

  /// Resolves the correct web root for phpMyAdmin by checking for common subdirectories
  String _resolvePmaWebRoot(String pmaPath) {
    // 1. Check if index.php is already in the root
    if (File(p.join(pmaPath, 'index.php')).existsSync()) {
      return pmaPath;
    }

    // 2. Check for 'latest' folder (common in some setups)
    final latestDir = Directory(p.join(pmaPath, 'latest'));
    if (latestDir.existsSync() &&
        File(p.join(latestDir.path, 'index.php')).existsSync()) {
      return latestDir.path;
    }

    // 3. Check for any subdirectory that contains index.php (e.g. phpMyAdmin-x.y.z-all-languages)
    try {
      final dir = Directory(pmaPath);
      if (dir.existsSync()) {
        final entities = dir.listSync();
        for (final entity in entities) {
          if (entity is Directory) {
            if (File(p.join(entity.path, 'index.php')).existsSync()) {
              return entity.path;
            }
          }
        }
      }
    } catch (_) {
      // Ignore errors during directory listing
    }

    return pmaPath; // Fallback to original path
  }

  Future<void> _configurePyenv(
    String installPath,
    Function(String) logInfo,
  ) async {
    if (Platform.isWindows) {
      logInfo('Configuring pyenv-win environment variables and PATH...');

      final pathService = _readPathService();
      final pyenvWinDir = p.join(installPath, 'pyenv-win');

      // Check if pyenv-win directory exists
      if (!Directory(pyenvWinDir).existsSync()) {
        logInfo(
          'Warning: pyenv-win directory not found at $pyenvWinDir. Skipping detailed config.',
        );
        return;
      }

      final binDir = p.join(pyenvWinDir, 'bin');
      final shimsDir = p.join(pyenvWinDir, 'shims');

      // Set environment variables
      await pathService.setUserEnvVar('PYENV', pyenvWinDir);
      await pathService.setUserEnvVar('PYENV_HOME', pyenvWinDir);
      await pathService.setUserEnvVar('PYENV_ROOT', pyenvWinDir);

      // Add to PATH
      await pathService.addRawPathToUserPath(binDir);
      await pathService.addRawPathToUserPath(shimsDir);

      logInfo(
        'pyenv-win configuration completed. Please restart your terminal/IDE to apply changes.',
      );
      return;
    }

    // Linux: real pyenv (github.com/pyenv/pyenv).
    // If bin/pyenv was extracted from a zip as a plain text file containing
    // "../libexec/pyenv", replace it with a valid executable shell launcher
    // or symlink so running bin/pyenv invokes libexec/pyenv directly.
    final binPyenv = File(p.join(installPath, 'bin', 'pyenv'));
    final libexecPyenv = File(p.join(installPath, 'libexec', 'pyenv'));
    if (binPyenv.existsSync() && libexecPyenv.existsSync()) {
      try {
        final isLink = FileSystemEntity.isLinkSync(binPyenv.path);
        if (!isLink) {
          final content = binPyenv.readAsStringSync().trim();
          if (content == '../libexec/pyenv' || content == 'libexec/pyenv') {
            // Write a robust POSIX launcher script that locates libexec relative to itself
            binPyenv.writeAsStringSync(
              '#!/bin/sh\n'
              'resolve_link() {\n'
              '  \$(type -p greadlink readlink | head -1) "\$1" 2>/dev/null || true\n'
              '}\n'
              'SELF="\${BASH_SOURCE[0]:-\$0}"\n'
              'while [ -L "\$SELF" ]; do\n'
              '  SELF="\$(resolve_link "\$SELF")"\n'
              'done\n'
              'BIN_DIR="\$(cd "\$(dirname "\$SELF")" && pwd)"\n'
              'exec "\$BIN_DIR/../libexec/pyenv" "\$@"\n',
            );
          }
        }
      } catch (e) {
        logInfo('Warning: Could not check/repair pyenv launcher: $e');
      }
    }

    final pathService = _readPathService();
    await ensureLinuxPermissions(installPath, logInfo: logInfo);
    await pathService.setUserEnvVar('PYENV_ROOT', installPath);
    await pathService.addRawPathToUserPath(p.join(installPath, 'bin'));
    await pathService.addRawPathToUserPath(p.join(installPath, 'shims'));
    logInfo(
      'pyenv configured. Add `eval "\$(pyenv init -)"` to your shell rc '
      'for full shim activation.',
    );
  }

  Future<void> cleanupPyenv(
    String installPath,
    Function(String) logInfo,
  ) async {
    if (Platform.isWindows) {
      logInfo('Cleaning up pyenv-win environment variables and PATH...');

      final pathService = _readPathService();
      final pyenvWinDir = p.join(installPath, 'pyenv-win');
      final binDir = p.join(pyenvWinDir, 'bin');
      final shimsDir = p.join(pyenvWinDir, 'shims');

      // Remove environment variables
      await pathService.removeUserEnvVar('PYENV');
      await pathService.removeUserEnvVar('PYENV_HOME');
      await pathService.removeUserEnvVar('PYENV_ROOT');

      // Remove from PATH
      await pathService.removeRawPathFromUserPath(binDir);
      await pathService.removeRawPathFromUserPath(shimsDir);

      logInfo('pyenv-win cleanup completed.');
      return;
    }

    logInfo('Cleaning up pyenv environment variables and PATH...');
    final pathService = _readPathService();
    await pathService.removeUserEnvVar('PYENV_ROOT');
    await pathService.removeRawPathFromUserPath(p.join(installPath, 'bin'));
    await pathService.removeRawPathFromUserPath(p.join(installPath, 'shims'));
    logInfo('pyenv cleanup completed.');
  }

  Future<void> _configureRustFS(
    AppModel app,
    String installPath,
    Function(String) logInfo,
  ) async {
    logInfo('Configuring RustFS storage directory...');
    final dataDir = Directory(p.join(AppConfig.dataDir, 'rustfs'));
    if (!dataDir.existsSync()) {
      await dataDir.create(recursive: true);
      logInfo('Created RustFS storage directory at ${dataDir.path}');
    }

    // Default configuration can be done via environment or arguments,
    // so here we just ensure the data path exists.
  }

  Future<void> _configureMeilisearch(
    String installPath,
    Function(String) logInfo,
  ) async {
    logInfo(
      'Configuring Meilisearch (Hybrid: Config in App, Data in Ponta Data)...',
    );
    final dataDir = Directory(p.join(AppConfig.dataDir, 'meilisearch'));
    if (!dataDir.existsSync()) {
      await dataDir.create(recursive: true);
    }

    final confFile = File(p.join(installPath, 'config.toml'));
    if (!confFile.existsSync()) {
      final buffer = StringBuffer();
      buffer.writeln(
        '# ======================== Ponta Managed Configuration =========================',
      );
      buffer.writeln('http_addr = "127.0.0.1:7700"');
      buffer.writeln('master_key = "${_generateSecret()}"');
      buffer.writeln('env = "development"');
      buffer.writeln('no_analytics = true');
      buffer.writeln(
        'db_path = "${p.join(dataDir.path, 'data.ms').replaceAll('\\', '/')}"',
      );

      await confFile.writeAsString(buffer.toString());
      logInfo('Applied managed configuration to ${confFile.path}');
    }
  }

  Future<void> _configureElasticsearch(
    String installPath,
    Function(String) logInfo,
  ) async {
    logInfo(
      'Configuring Elasticsearch (Hybrid: Config in App, Data in Ponta Data)...',
    );
    final esDataDir = Directory(p.join(AppConfig.dataDir, 'elasticsearch'));
    final dataPath = Directory(p.join(esDataDir.path, 'data'));
    final logsPath = Directory(p.join(esDataDir.path, 'logs'));

    if (!esDataDir.existsSync()) await esDataDir.create(recursive: true);
    if (!dataPath.existsSync()) await dataPath.create(recursive: true);
    if (!logsPath.existsSync()) await logsPath.create(recursive: true);

    // Edit config directly in the installPath/config directory
    final confFile = File(p.join(installPath, 'config', 'elasticsearch.yml'));

    if (confFile.existsSync()) {
      final buffer = StringBuffer();
      buffer.writeln(
        '# ======================== Ponta Managed Configuration =========================',
      );
      buffer.writeln('cluster.name: "ponta-cluster"');
      buffer.writeln('node.name: "ponta-node-1"');
      buffer.writeln('network.host: 127.0.0.1');
      buffer.writeln('http.port: 9200');
      buffer.writeln('discovery.type: single-node');
      buffer.writeln('xpack.security.enabled: true');
      buffer.writeln('xpack.security.enrollment.enabled: false');
      buffer.writeln('ingest.geoip.downloader.enabled: false');

      // Points data and logs to the managed Ponta data directory
      buffer.writeln('path.data: "${dataPath.path.replaceAll('\\', '/')}"');
      buffer.writeln('path.logs: "${logsPath.path.replaceAll('\\', '/')}"');

      await confFile.writeAsString(buffer.toString());
      logInfo('Applied managed elasticsearch.yml to ${confFile.path}');

      // Generate and store bootstrap password for the elastic user.
      // ES requires ELASTIC_PASSWORD env var when security is enabled but
      // enrollment is disabled — otherwise it starts with an unknown password.
      final passwordFile = File(p.join(esDataDir.path, 'elastic-password.txt'));
      if (!passwordFile.existsSync()) {
        final password = _generateSecret(length: 24);
        await passwordFile.writeAsString(password);
        if (Platform.isLinux || Platform.isMacOS) {
          await Process.run('chmod', ['600', passwordFile.path]);
        }
        logInfo(
          'Generated elastic user bootstrap password at ${passwordFile.path}',
        );
      }
    }
  }

  /// Downloads composer.phar and creates cross-shell composer wrappers in Ponta bin directory.
  /// The wrapper uses `php` from PATH, so it will use whichever PHP version
  /// the user has added to PATH or the default PHP.
  Future<void> _installComposer(Function(String) logInfo) async {
    final composerPhar = File(p.join(PathService.binDir, 'composer.phar'));
    final composerShimPaths = PathService.shimPathsFor(
      PathService.binDir,
      'composer',
    );

    // Skip download if already installed, but still remove legacy PowerShell shim
    // and ensure Composer global bin is on PATH.
    if (composerPhar.existsSync() &&
        composerShimPaths.every((path) => File(path).existsSync())) {
      final legacyPowerShellShim = File(
        p.join(PathService.binDir, 'composer.ps1'),
      );
      if (legacyPowerShellShim.existsSync()) {
        await legacyPowerShellShim.delete();
      }
      await _ensureComposerGlobalBinInPath(logInfo);
      logInfo('Composer already installed, skipping download.');
      return;
    }

    logInfo('Installing Composer...');

    // Ensure bin directory exists
    final binDir = Directory(PathService.binDir);
    if (!binDir.existsSync()) {
      await binDir.create(recursive: true);
    }

    try {
      if (composerPhar.existsSync()) {
        logInfo('composer.phar exists, repairing Composer wrappers...');
        await _writeComposerWrappers(logInfo);
        await _ensureComposerGlobalBinInPath(logInfo);
        return;
      }

      // Download composer.phar
      logInfo('Downloading composer.phar...');
      await _dio.download(
        'https://getcomposer.org/download/latest-stable/composer.phar',
        composerPhar.path,
      );
      logInfo('composer.phar downloaded to ${composerPhar.path}');

      await _writeComposerWrappers(logInfo);

      await _ensureComposerGlobalBinInPath(logInfo);

      logInfo('Composer installed successfully.');
    } catch (e) {
      logInfo('Warning: Failed to install Composer: $e');
      // Non-fatal: PHP installation should still succeed even if Composer fails
    }
  }

  /// Per-user Composer global bin directory for global packages.
  @visibleForTesting
  static String composerGlobalBinDir({
    bool? isWindows,
    String? home,
    String? appData,
  }) {
    final windows = isWindows ?? Platform.isWindows;
    final context = windows ? p.windows : p.posix;
    if (windows) {
      final dir = appData ?? Platform.environment['APPDATA'];
      if (dir == null || dir.isEmpty) return '';
      return context.join(dir, 'Composer', 'vendor', 'bin');
    }
    final homeDir = home ?? Platform.environment['HOME'] ?? '';
    if (homeDir.isEmpty) return '';
    return context.join(homeDir, '.config', 'composer', 'vendor', 'bin');
  }

  Future<void> _ensureComposerGlobalBinInPath(Function(String) logInfo) async {
    final pathService = _readPathService();
    await pathService.ensurePontaBinInPath();

    final composerBinPath = composerGlobalBinDir();
    if (composerBinPath.isEmpty) return;
    await pathService.addRawPathToUserPath(composerBinPath);
    logInfo('Added Composer global bin directory to PATH: $composerBinPath');
  }

  Future<void> _writeComposerWrappers(Function(String) logInfo) async {
    final batContent =
        '@echo off\r\nphp "%~dp0composer.phar" %*\r\nexit /b %ERRORLEVEL%\r\n';
    await File(p.join(PathService.binDir, 'composer.bat'))
        .writeAsString(batContent);
    await File(p.join(PathService.binDir, 'composer.cmd'))
        .writeAsString(batContent);
    await File(p.join(PathService.binDir, 'composer')).writeAsString(
      '#!/usr/bin/env sh\n'
      r'script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)'
      '\n'
      r'composer_phar="$script_dir/composer.phar"'
      '\n'
      r'case "$(uname -r 2>/dev/null | tr A-Z a-z)" in'
      '\n'
      '  *microsoft*|*wsl*)\n'
      r'    case "$composer_phar" in'
      '\n'
      r'      /mnt/*) drive=$(printf "%s" "$composer_phar" | cut -d/ -f3 | tr A-Z a-z); rest=$(printf "%s" "$composer_phar" | cut -d/ -f4-); composer_phar="$drive:/$rest" ;;'
      '\n'
      r'    esac'
      '\n'
      '    ;;\n'
      'esac\n'
      r'exec php "$composer_phar" "$@"'
      '\n',
    );
    if (Platform.isLinux) {
      final shim = File(p.join(PathService.binDir, 'composer'));
      if (shim.existsSync()) {
        await Process.run('chmod', ['755', shim.path]);
      }
    }
    final legacyPowerShellShim = File(
      p.join(PathService.binDir, 'composer.ps1'),
    );
    if (legacyPowerShellShim.existsSync()) {
      await legacyPowerShellShim.delete();
    }
    logInfo('Created cross-shell composer wrappers in ${PathService.binDir}');
  }

  /// Removes composer.phar and cross-shell Composer wrappers from Ponta bin directory.
  /// Call this when the last PHP version is uninstalled.
  Future<void> uninstallComposer() async {
    final composerPhar = File(p.join(PathService.binDir, 'composer.phar'));
    final composerShimPaths = [
      ...PathService.shimPathsFor(PathService.binDir, 'composer'),
      p.join(PathService.binDir, 'composer.ps1'),
    ];

    if (composerPhar.existsSync()) {
      await composerPhar.delete();
      _logger.info('Removed composer.phar');
    }
    for (final path in composerShimPaths) {
      final file = File(path);
      if (file.existsSync()) {
        await file.delete();
      }
    }
    _logger.info('Removed Composer wrappers');
  }

  @visibleForTesting
  Future<void> configureIsolatedRedis(
    AppModel app,
    Function(String) logInfo,
  ) async {
    final redisDir = Directory(p.join(AppConfig.dataDir, 'redis'));
    if (!redisDir.existsSync()) {
      redisDir.createSync(recursive: true);
    }
    final confFile = File(p.join(redisDir.path, 'redis.conf'));
    if (!confFile.existsSync()) {
      final normalizedDir = redisDir.path.replaceAll('\\', '/');
      final content =
          '''
# Ponta isolated Redis configuration
daemonize no
port 6379
bind 127.0.0.1
dir "$normalizedDir"
pidfile "$normalizedDir/redis.pid"
dbfilename dump.rdb
appendonly no
''';
      await confFile.writeAsString(content);
      logInfo('Generated isolated Redis config at: ${confFile.path}');
    }
  }

  @visibleForTesting
  Future<void> configureIsolatedPhpFpm(
    AppModel app,
    int port,
    Function(String) logInfo,
  ) async {
    final phpDir = Directory(p.join(AppConfig.baseDir, 'php', app.appId));
    if (!phpDir.existsSync()) {
      phpDir.createSync(recursive: true);
    }
    await Directory(AppConfig.logsDir).create(recursive: true);
    final confFile = File(p.join(phpDir.path, 'php-fpm.conf'));
    if (!confFile.existsSync()) {
      final logsDirNormalized = AppConfig.logsDir
          .replaceAll('\\', '/')
          .replaceAll('"', '\\"');
      final content =
          '''
[global]
error_log = "$logsDirNormalized/${app.appId}-fpm.error.log"
daemonize = no

[www]
listen = 127.0.0.1:$port
pm = ondemand
pm.max_children = 10
pm.process_idle_timeout = 10s
pm.max_requests = 500
catch_workers_output = yes
''';
      await confFile.writeAsString(content);
      logInfo('Generated isolated PHP-FPM config at: ${confFile.path}');
    }
  }

  @visibleForTesting
  Future<void> configureApacheBundle(
    AppModel app,
    String installPath,
    Function(String) logInfo, {
    bool? allowLanAccess,
    bool? isSslInstalled,
    String? certPath,
    String? keyPath,
  }) async {
    final confFile = File(p.join(installPath, 'conf', 'httpd.conf'));
    if (!confFile.existsSync()) {
      // The generated isolated config is what the service manager launches
      // (`httpd -f <vhosts>/apache/_httpd.conf`), so continuing here would
      // leave the app installed but unable to start. Fail loudly instead.
      throw Exception(
        'Apache bundle config not found at ${confFile.path}; '
        'cannot generate the isolated configuration.',
      );
    }

    final apacheVhostsDir = Directory(p.join(AppConfig.vhostsDir, 'apache'));
    if (!apacheVhostsDir.existsSync()) {
      await apacheVhostsDir.create(recursive: true);
    }
    final logsDir = Directory(AppConfig.logsDir);
    if (!logsDir.existsSync()) {
      await logsDir.create(recursive: true);
    }
    final isolatedConf = File(
      p.join(apacheVhostsDir.path, ApacheConfigBuilder.mainConfigFileName),
    );

    final effectiveSsl = isSslInstalled ?? false;
    final effectiveLan = allowLanAccess ?? false;

    final content = await confFile.readAsString();
    final updatedContent = ApacheConfigBuilder.buildBundleConfig(
      initialContent: content,
      serverRoot: installPath,
      documentRoot: AppConfig.webserverRoot,
      vhostsDir: apacheVhostsDir.path,
      logsDir: AppConfig.logsDir,
      allowLanAccess: effectiveLan,
      isSslInstalled: effectiveSsl,
      certPath: certPath,
      keyPath: keyPath,
    );

    await isolatedConf.writeAsString(updatedContent);
    logInfo('Generated isolated Apache configuration at: ${isolatedConf.path}');

    if (Platform.isLinux) {
      await _setLinuxCapabilityForWebserver(
        p.join(installPath, 'lib', 'musl', 'ld-musl-x86_64.so.1'),
        logInfo,
      );
    }
  }

  /// Ensures `unix_socket_directories = '/tmp'` is set in PostgreSQL config.
  /// On Linux, PostgreSQL package builds default to `/var/run/postgresql` which
  /// requires root permissions to create lock files and sockets, causing permission
  /// denied errors when running as a regular user.
  static String ensurePostgresUnixSocketDirectory(String confContent) {
    if (confContent.contains(
      RegExp(r"^#?unix_socket_directories\s*=", multiLine: true),
    )) {
      return confContent.replaceAll(
        RegExp(r"^#?unix_socket_directories\s*=\s*'.*?'", multiLine: true),
        "unix_socket_directories = '/tmp'",
      );
    } else {
      final prefix = (confContent.isNotEmpty && !confContent.endsWith('\n'))
          ? '\n'
          : '';
      return '$confContent${prefix}unix_socket_directories = \'/tmp\'\n';
    }
  }

  @visibleForTesting
  Future<void> configureIsolatedPostgresql(
    AppModel app,
    String version,
    String initdbPath,
    Function(String) logInfo, {
    Future<ProcessResult> Function(String, List<String>)? runProcess,
    bool? isLinux,
    bool allowLanAccess = false,
  }) async {
    final onLinux = isLinux ?? Platform.isLinux;
    final clusterName = 'postgresql-$version';
    final dataDir = Directory(p.join(AppConfig.dataDir, clusterName));
    if (dataDir.existsSync() && dataDir.listSync().isNotEmpty) {
      logInfo('PostgreSQL data directory already initialized: ${dataDir.path}');
      return;
    }

    if (!dataDir.existsSync()) {
      dataDir.createSync(recursive: true);
    }

    // Set 0700 permissions required by initdb on POSIX
    final runner = runProcess ?? Process.run;
    if (onLinux) {
      try {
        final chmodResult = await runner('chmod', ['700', dataDir.path]);
        if (chmodResult.exitCode != 0) {
          logInfo(
            'Warning: chmod 700 failed on ${dataDir.path}: ${chmodResult.stderr}',
          );
        }
      } catch (e) {
        logInfo(
          'Warning: Could not set 0700 permissions on ${dataDir.path}: $e',
        );
      }
    }

    // Write the password file to a temp location OUTSIDE the data dir first.
    // initdb refuses to run in a non-empty directory, so writing
    // postgres-password.txt into dataDir before initdb would cause failure.
    final tempDir = await Directory.systemTemp.createTemp('ponta-pg-pw-');
    final passwordFile = File(p.join(tempDir.path, 'postgres-password.txt'));
    if (!passwordFile.existsSync()) {
      await passwordFile.writeAsString(_generateSecret());
    }

    final args = [
      '-D',
      dataDir.path,
      '-E',
      'UTF8',
      '-U',
      'postgres',
      '--locale=C',
      '-A',
      'scram-sha-256',
      '--pwfile',
      passwordFile.path,
    ];

    try {
      if (!File(initdbPath).existsSync()) {
        throw Exception(
          'initdb not found at $initdbPath; cannot initialize the cluster.',
        );
      }
      logInfo('Running initdb: $initdbPath ${args.join(' ')}');
      final result = await runner(initdbPath, args);

      if (result.exitCode != 0) {
        logInfo('initdb stdout: ${result.stdout}');
        logInfo('initdb stderr: ${result.stderr}');
        throw Exception(
          'initdb failed (exit code ${result.exitCode}): ${result.stderr}',
        );
      }

      final destPasswordFile = File(
        p.join(dataDir.path, 'postgres-password.txt'),
      );
      if (!destPasswordFile.existsSync()) {
        await passwordFile.copy(destPasswordFile.path);
      }
    } finally {
      try {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      } catch (e) {
        logInfo('Warning: Could not clean up temp password dir: $e');
      }
    }

    final confFile = File(p.join(dataDir.path, 'postgresql.conf'));
    if (confFile.existsSync()) {
      var conf = await confFile.readAsString();
      final listenAddress = allowLanAccess ? '*' : '127.0.0.1';
      conf = conf.replaceAll(
        RegExp(r"^#?listen_addresses\s*=\s*'.*?'", multiLine: true),
        "listen_addresses = '$listenAddress'",
      );
      if (onLinux) {
        conf = ensurePostgresUnixSocketDirectory(conf);
      }
      await confFile.writeAsString(conf);
    }

    // `initdb -A scram-sha-256` writes a pg_hba.conf that only admits
    // localhost, so `listen_addresses = '*'` alone would still refuse every
    // remote client. Append the LAN rule when (and only when) LAN access was
    // requested, idempotently.
    if (allowLanAccess) {
      final hbaFile = File(p.join(dataDir.path, 'pg_hba.conf'));
      if (hbaFile.existsSync()) {
        final hba = await hbaFile.readAsString();
        if (hba.contains('0.0.0.0/0')) {
          logInfo(
            'PostgreSQL pg_hba.conf already allows LAN clients: ${hbaFile.path}',
          );
        } else {
          final prefix = hba.isNotEmpty && !hba.endsWith('\n') ? '\n' : '';
          await hbaFile.writeAsString(
            '$hba${prefix}host    all             all             '
            '0.0.0.0/0               scram-sha-256\n'
            'host    all             all             '
            '::/0                    scram-sha-256\n',
          );
          logInfo(
            'Enabled LAN access in PostgreSQL pg_hba.conf: ${hbaFile.path}',
          );
        }
      } else {
        logInfo(
          'Warning: PostgreSQL pg_hba.conf not found at ${hbaFile.path}; LAN access not enabled',
        );
      }
    }
    logInfo('Initialized isolated PostgreSQL cluster at ${dataDir.path}');
  }
}
