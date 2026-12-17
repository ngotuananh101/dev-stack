import 'package:flutter_riverpod/misc.dart' show Override;

import '../../core/database/app_database_provider.dart';
import '../../features/system/data/desktop_system_probe.dart';
import '../../features/system/presentation/providers/system_info_dependencies.dart';

List<Override> systemOverrides({DesktopSystemProbe? probe}) => [
  systemInfoReaderProvider.overrideWith((ref) {
    final desktopProbe = probe ?? DesktopSystemProbe();
    return () => desktopProbe.read(
      () =>
          ref
                  .read(appDatabaseProvider)
                  .select('SELECT sqlite_version()')
                  .single
                  .values
                  .single
              as String,
    );
  }),
];
