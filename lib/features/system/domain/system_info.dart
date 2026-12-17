import 'build_info.dart';

class SystemInfo {
  final String rawOutput;
  final String operatingSystem;
  final BuildInfo buildInfo;
  final String appVersion;
  final String dartVersion;
  final String sqliteVersion;
  final String appPath;
  final String userDataPath;
  final DateTime generatedAt;

  const SystemInfo({
    required this.rawOutput,
    required this.operatingSystem,
    required this.buildInfo,
    required this.appVersion,
    required this.dartVersion,
    required this.sqliteVersion,
    required this.appPath,
    required this.userDataPath,
    required this.generatedAt,
  });
}
