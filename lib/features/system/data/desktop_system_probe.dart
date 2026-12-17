import 'dart:io';

import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../domain/build_info.dart';
import '../domain/system_info.dart';
import 'linux_system_probe.dart';

typedef DesktopPlatformInfo = ({String rawOutput, String operatingSystem});

class DesktopSystemProbe {
  DesktopSystemProbe({
    Future<DesktopPlatformInfo> Function()? readPlatformInfo,
    BuildInfo Function()? readBuildInfo,
    Future<String> Function()? readAppVersion,
    String Function()? readDartVersion,
    String Function()? readAppPath,
    Future<String> Function()? readUserDataPath,
    DateTime Function()? clock,
  }) : _readPlatformInfo = readPlatformInfo ?? collectPlatformInfo,
       _readBuildInfo = readBuildInfo ?? _buildInfo,
       _readAppVersion = readAppVersion ?? _appVersion,
       _readDartVersion = readDartVersion ?? _dartVersion,
       _readAppPath = readAppPath ?? resolveAppPath,
       _readUserDataPath = readUserDataPath ?? _userDataPath,
       _clock = clock ?? DateTime.now;

  final Future<DesktopPlatformInfo> Function() _readPlatformInfo;
  final BuildInfo Function() _readBuildInfo;
  final Future<String> Function() _readAppVersion;
  final String Function() _readDartVersion;
  final String Function() _readAppPath;
  final Future<String> Function() _readUserDataPath;
  final DateTime Function() _clock;

  Future<SystemInfo> read(String Function() readDatabaseVersion) async {
    final sqliteVersion = readDatabaseVersion();
    final platformInfo = await _readPlatformInfo();
    final buildInfo = _readBuildInfo();
    String appVersion;
    try {
      appVersion = await _readAppVersion();
    } catch (_) {
      appVersion = 'unknown';
    }
    final userDataPath = await _readUserDataPath();

    return SystemInfo(
      rawOutput: platformInfo.rawOutput,
      operatingSystem: platformInfo.operatingSystem,
      buildInfo: buildInfo,
      appVersion: appVersion,
      dartVersion: _readDartVersion(),
      sqliteVersion: sqliteVersion,
      appPath: _readAppPath(),
      userDataPath: userDataPath,
      generatedAt: _clock(),
    );
  }

  /// Windows keeps `systeminfo` verbatim. Linux builds a structured report
  /// from procfs/sysfs and the tools that happen to be installed.
  static Future<String> collectRawOutput({
    bool? isWindows,
    Future<ProcessResult> Function(String, List<String>)? run,
    LinuxSystemProbe? linuxProbe,
  }) async {
    final runner = run ?? Process.run;
    if (isWindows ?? Platform.isWindows) {
      try {
        final res = await runner('systeminfo', []);
        return res.stdout.toString();
      } catch (_) {
        return '';
      }
    }

    final probe =
        linuxProbe ??
        LinuxSystemProbe(
          run: (exe, args) async => (await runner(exe, args)).stdout.toString(),
        );
    return probe.describe();
  }

  static Future<DesktopPlatformInfo> collectPlatformInfo({
    bool? isWindows,
    Future<ProcessResult> Function(String, List<String>)? run,
    LinuxSystemProbe? linuxProbe,
  }) async {
    final windows = isWindows ?? Platform.isWindows;
    return (
      rawOutput: await collectRawOutput(
        isWindows: windows,
        run: run,
        linuxProbe: linuxProbe,
      ),
      operatingSystem: windows ? 'Windows' : 'Linux',
    );
  }

  /// Use the installed executable or AppImage, not the working directory or
  /// the AppImage's ephemeral mount.
  static String resolveAppPath({
    String? resolvedExecutable,
    String? appImage,
    bool? isWindows,
  }) {
    final windows = isWindows ?? Platform.isWindows;
    final context = windows ? p.windows : p.posix;
    final executable = resolvedExecutable ?? Platform.resolvedExecutable;
    final appImagePath = appImage ?? Platform.environment['APPIMAGE'];
    final target = (appImagePath == null || appImagePath.isEmpty)
        ? executable
        : appImagePath;
    return context.dirname(target);
  }

  static BuildInfo _buildInfo() => BuildInfo.fromValues(const {
    'BUILD_TIME': String.fromEnvironment('BUILD_TIME'),
    'BUILD_SHA': String.fromEnvironment('BUILD_SHA'),
    'BUILD_BRANCH': String.fromEnvironment('BUILD_BRANCH'),
    'BUILD_DIRTY': String.fromEnvironment('BUILD_DIRTY'),
    'FRAMEWORK_VERSION': String.fromEnvironment('FRAMEWORK_VERSION'),
    'FRAMEWORK_REVISION': String.fromEnvironment('FRAMEWORK_REVISION'),
    'ENGINE_REVISION': String.fromEnvironment('ENGINE_REVISION'),
    'ENGINE_COMMIT_DATE': String.fromEnvironment('ENGINE_COMMIT_DATE'),
  });

  static Future<String> _appVersion() async {
    final packageInfo = await PackageInfo.fromPlatform();
    return '${packageInfo.version}+${packageInfo.buildNumber}';
  }

  static String _dartVersion() => Platform.version.split(' ')[0];

  static Future<String> _userDataPath() async =>
      (await getApplicationSupportDirectory()).path;
}
