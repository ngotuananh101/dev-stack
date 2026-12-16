import 'package:flutter_riverpod/misc.dart' show Override;

import '../../core/config/app_config.dart';
import '../../features/apps/data/apps_provider.dart';
import '../../features/logs/data/local_log_files.dart';
import '../../features/logs/domain/log_sources.dart';
import '../../features/logs/presentation/providers/logs_dependencies.dart';

List<Override> logsOverrides({LogFiles? files}) => [
  logFilesPortProvider.overrideWith(
    (ref) => files ?? LocalLogFiles(logsDirectory: () => AppConfig.logsDir),
  ),
  serviceLogSourcesProvider.overrideWith((ref) {
    final apps = ref.watch(appsProvider).value ?? const [];
    return List.unmodifiable(
      apps
          .where((app) => app.isService && app.isInstalled)
          .map(
            (app) => ServiceLogSource(
              id: app.appId,
              name: app.name,
              isRunning: app.serviceStatus == 'running',
              lines: app.serviceLogs,
            ),
          ),
    );
  }),
  clearServiceLogProvider.overrideWith(
    (ref) => (id) {
      final owner = ref.read(appsProvider.notifier);
      final current = owner
          .readPublishedApps()
          .where((app) => app.appId == id && app.isService && app.isInstalled)
          .firstOrNull;
      if (current == null) return;
      current.serviceLogs.clear();
      owner.notifyUpdate(force: true);
    },
  ),
];
