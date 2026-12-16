import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;

import 'package:url_launcher/url_launcher.dart';

import '../../core/database/app_database_provider.dart';
import '../../core/security/local_secret_vault.dart';
import '../../features/apps/data/apps_provider.dart';
import '../../features/apps/domain/app_model.dart';
import '../../features/databases/application/database_workflow.dart';
import '../../features/databases/application/redis_workflow.dart';
import '../../features/databases/data/database_engine_cli.dart';
import '../../features/databases/data/database_records_adapter.dart';
import '../../features/databases/data/redis_cli.dart';
import '../../features/databases/data/sqlite_database_records_store.dart';
import '../../features/databases/domain/database_runtime.dart';
import '../../features/databases/domain/redis_gateway.dart';
import '../../features/databases/presentation/providers/database_runtime.dart';
import '../../features/databases/presentation/providers/databases_controller.dart';
import '../../features/databases/presentation/providers/redis_controller.dart';
import '../../shared/providers/error_provider.dart';

List<Override> databasesOverrides({RedisGateway? redis}) => [
  redisGatewayProvider.overrideWith((ref) => redis ?? RedisCli()),
  redisWorkflowProvider.overrideWith(
    (ref) => RedisWorkflow(ref.watch(redisGatewayProvider)),
  ),
  databaseRecordsProvider.overrideWith(
    (ref) => DatabaseRecordsAdapter(
      SqliteDatabaseRecordsStore(ref.watch(appDatabaseProvider)),
      LocalSecretVault.getInstance,
    ),
  ),
  databaseWorkflowProvider.overrideWith(
    (ref) => DatabaseWorkflow(
      ref.watch(databaseRecordsProvider),
      DatabaseEngineCli(),
      DateTime.now,
    ),
  ),
  databaseAppsProvider.overrideWith((ref) => ref.watch(appsProvider)),
  databaseRuntimeProvider.overrideWith(_DatabaseRuntime.new),
  databaseErrorProvider.overrideWith((ref) => ref.watch(appErrorProvider)),
];

final class _DatabaseRuntime implements DatabaseRuntime {
  _DatabaseRuntime(this._ref);
  final Ref _ref;

  // Runtime settings can invalidate Apps while the database page stays open.
  Apps get _owner => _ref.read(appsProvider.notifier);

  @override
  Future<void> openPhpMyAdmin() async {
    final url = Uri.parse('http://localhost/phpmyadmin/');
    if (await canLaunchUrl(url)) await launchUrl(url);
  }

  @override
  Future<void> openApp(AppModel app) => _owner.openApp(app);
  @override
  Future<void> startService(AppModel app) => _owner.startService(app);
  @override
  Future<void> stopService(AppModel app) => _owner.stopService(app);
  @override
  Future<void> restartService(AppModel app) => _owner.restartService(app);
  @override
  void clearError() => _ref.read(appErrorProvider.notifier).clearError();
}
