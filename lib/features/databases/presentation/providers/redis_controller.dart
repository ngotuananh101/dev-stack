import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/utils/batch_models.dart';
import '../../../apps/domain/app_model.dart';
import '../../application/redis_workflow.dart';
import '../../domain/redis_gateway.dart';
import '../../domain/redis_key.dart';

final redisGatewayProvider = Provider<RedisGateway>(
  (ref) => throw StateError('Bind redisGatewayProvider via databasesOverrides'),
);
final redisWorkflowProvider = Provider<RedisWorkflow>(
  (ref) =>
      throw StateError('Bind redisWorkflowProvider via databasesOverrides'),
);
final redisProvider = AsyncNotifierProvider.autoDispose<Redis, List<RedisKey>>(
  Redis.new,
);
final redisDbStatsProvider = FutureProvider.autoDispose
    .family<Map<int, int>, AppModel>((ref, app) async {
      final path = app.cliFilePath;
      if (path == null) return {};
      return ref.watch(redisGatewayProvider).stats(path);
    });

class Redis extends AsyncNotifier<List<RedisKey>> {
  CancelToken? _activeFetch;
  ({String? path, int index, String query})? _selection;
  int _generation = 0;

  @override
  FutureOr<List<RedisKey>> build() {
    ref.onDispose(cancelFetch);
    return [];
  }

  /// Already-started commands may finish. No subsequent probes or stale refreshes.
  void cancelFetch() {
    _generation++;
    _selection = null;
    _activeFetch?.cancel();
    _activeFetch = null;
  }

  Future<void> fetchKeys(
    AppModel app,
    int dbIndex, {
    String query = '*',
  }) async {
    if (!ref.mounted) return;
    cancelFetch();
    final path = app.cliFilePath;
    _selection = (path: path, index: dbIndex, query: query);
    final cancel = _activeFetch = CancelToken();
    state = const AsyncValue.loading();
    final result = await AsyncValue.guard(() async {
      if (path == null) throw Exception('Redis CLI not found');
      return ref
          .read(redisWorkflowProvider)
          .fetch(path, dbIndex, query, cancel);
    });
    if (cancel.isCancelled || !ref.mounted) return;
    _activeFetch = null;
    state = result;
  }

  Future<String> preview(
    AppModel app,
    int index,
    String key,
    String type,
  ) async {
    final path = app.cliFilePath;
    if (path == null) return '';
    return ref.read(redisWorkflowProvider).preview(path, index, key, type);
  }

  Future<bool> checkKeyExists(AppModel app, int dbIndex, String key) async {
    final path = app.cliFilePath;
    if (path == null) return false;
    return ref.read(redisGatewayProvider).exists(path, dbIndex, key);
  }

  Future<void> _mutate(
    AppModel app,
    int index,
    Future<void> Function(RedisWorkflow, String) write,
  ) async {
    final path = app.cliFilePath;
    if (path == null) return;
    final generation = _generation;
    await write(ref.read(redisWorkflowProvider), path);
    if (!ref.mounted || path != app.cliFilePath) return;
    final selection = _selection;
    if (selection == null && generation != _generation) return;
    if (selection != null &&
        (selection.path != path || selection.index != index)) {
      return;
    }
    await fetchKeys(app, index, query: selection?.query ?? '*');
  }

  Future<void> setKey(
    AppModel app,
    int dbIndex,
    String key,
    String value, {
    int? ttl,
  }) => _mutate(
    app,
    dbIndex,
    (workflow, path) => workflow.setKey(path, dbIndex, key, value, ttl),
  );

  Future<void> deleteKey(AppModel app, int dbIndex, String key) => _mutate(
    app,
    dbIndex,
    (workflow, path) => workflow.deleteKey(path, dbIndex, key),
  );

  Future<void> clearDb(AppModel app, int dbIndex) => _mutate(
    app,
    dbIndex,
    (workflow, path) => workflow.clearDb(path, dbIndex),
  );
}
