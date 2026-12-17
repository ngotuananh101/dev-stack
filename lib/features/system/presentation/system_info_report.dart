import 'package:intl/intl.dart';

import '../domain/system_info.dart';

String formatSystemInfoReport(SystemInfo info) {
  const separator =
      '============================================================';
  final build = info.buildInfo;
  final timestamp = DateFormat('yyyy-MM-dd HH:mm:ss').format(info.generatedAt);
  return (StringBuffer()
        ..writeln(separator)
        ..writeln('SYSTEM INFORMATION')
        ..writeln(separator)
        ..writeln()
        // Keep the platform block verbatim, including Windows line endings.
        ..writeln(info.rawOutput)
        ..writeln()
        ..writeln(separator)
        ..writeln('[APPLICATION]')
        ..writeln('App Version         : ${info.appVersion}')
        ..writeln(
          'Framework           : ${build.frameworkLabel(info.operatingSystem)}',
        )
        ..writeln('Dart SDK            : ${info.dartVersion}')
        ..writeln('Database            : SQLite ${info.sqliteVersion}')
        ..writeln('Engine              : ${build.engineLabel}')
        ..writeln('App Path            : ${info.appPath}')
        ..writeln('User Data           : ${info.userDataPath}')
        ..writeln()
        ..writeln('[BUILD]')
        ..writeln('Build Time          : ${build.buildTimeLabel}')
        ..writeln('Build SHA           : ${build.shaLabel}')
        ..writeln()
        ..writeln(separator)
        ..writeln('Generated at: $timestamp')
        ..writeln(separator))
      .toString();
}
