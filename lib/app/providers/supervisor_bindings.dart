import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:path/path.dart' as p;

import '../../core/config/app_config.dart';
import '../../core/database/app_database_provider.dart';
import '../../core/services/log_service.dart';
import '../../features/supervisor/application/supervisor_manager.dart';
import '../../features/supervisor/data/sqlite_supervisor_store.dart';
import '../../features/supervisor/data/supervisor_file_logs.dart';
import '../../features/supervisor/data/supervisor_process_adapter.dart';
import '../../features/supervisor/domain/supervisor_process.dart';
import '../../features/supervisor/presentation/providers/supervisor_dependencies.dart';

/// Desktop lifecycle and presentation resolve the same keep-alive runtime.
List<Override> supervisorOverrides({
  SupervisorSpawner? spawner,
  SupervisorTreeKiller? treeKiller,
  SupervisorTreeKillerSync? treeKillerSync,
  SupervisorLogOpener? openLog,
}) => [
  supervisorProgramStoreProvider.overrideWith(
    (ref) => SqliteSupervisorStore(ref.watch(appDatabaseProvider)),
  ),
  supervisorManagerProvider.overrideWith((ref) {
    const process = SupervisorProcessAdapter();
    final logs = SupervisorFileLogs(
      baseDirectory: () => p.join(AppConfig.baseDir, 'logs'),
    );
    final manager = SupervisorManager(
      store: ref.watch(supervisorProgramStoreProvider),
      spawner: spawner ?? process.spawn,
      treeKiller: treeKiller ?? process.stop,
      treeKillerSync: treeKillerSync ?? process.killSync,
      directoryExists: process.directoryExists,
      openLog: openLog ?? logs.open,
      now: DateTime.now,
      delay: Future<void>.delayed,
      reportError: AppLogger.error,
    );
    ref.onDispose(manager.dispose);
    return manager;
  }),
];
