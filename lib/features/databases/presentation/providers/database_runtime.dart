import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../apps/domain/app_model.dart';
import '../../domain/database_runtime.dart';

final databaseRuntimeProvider = Provider<DatabaseRuntime>(
  (ref) =>
      throw StateError('Bind databaseRuntimeProvider via databasesOverrides'),
);
final databaseAppsProvider = Provider<AsyncValue<List<AppModel>>>(
  (ref) => throw StateError('Bind databaseAppsProvider via databasesOverrides'),
);
final databaseErrorProvider = Provider.autoDispose<String?>(
  (ref) =>
      throw StateError('Bind databaseErrorProvider via databasesOverrides'),
);

final installedDatabaseEnginesProvider = Provider.autoDispose((ref) {
  return ref
      .watch(databaseAppsProvider)
      .whenData(
        (apps) => [
          for (final app in apps)
            if (app.isInstalled &&
                app.categories.any((c) => c.toLowerCase() == 'database'))
              app,
        ],
      );
});

final databaseToolsProvider = Provider.autoDispose((ref) {
  final apps = ref.watch(databaseAppsProvider).value ?? const <AppModel>[];
  AppModel? installed(String id) =>
      apps.where((app) => app.appId == id && app.isInstalled).firstOrNull;
  return (
    heidiSql: installed('heidisql'),
    mongoCompass: installed('mongodb-compass'),
    hasPhpMyAdmin: installed('phpMyAdmin') != null,
  );
});
