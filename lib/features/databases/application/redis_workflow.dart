import 'dart:convert';

import '../../../shared/utils/batch_models.dart';
import '../../../shared/utils/bounded_runner.dart';
import '../domain/redis_gateway.dart';
import '../domain/redis_key.dart';

final class RedisWorkflow {
  RedisWorkflow(this._gateway);
  final RedisGateway _gateway;

  static const maxProbedKeys = 50;
  static const _probeConcurrency = 8;
  static const _scanPageSize = 500;
  static const _maxScanIterations = 20;

  Future<List<RedisKey>> fetch(
    String path,
    int index,
    String query,
    CancelToken cancel,
  ) async {
    final pattern = query.isEmpty ? '*' : query;
    final keys = <String>{};
    var cursor = '0';
    for (var page = 0; page < _maxScanIterations; page++) {
      if (cancel.isCancelled) return const [];
      final result = await _gateway.scan(
        path,
        index,
        cursor,
        pattern,
        _scanPageSize,
      );
      if (cancel.isCancelled) return const [];
      for (final key in result.keys) {
        keys.add(key);
        if (keys.length == maxProbedKeys) break;
      }
      cursor = result.cursor;
      if (cursor == '0' || keys.length == maxProbedKeys) break;
    }
    final results = await runBounded<String, RedisKey?>(
      keys.toList(),
      _probeConcurrency,
      (key, _) => _describe(path, index, key, cancel),
      cancel: cancel,
    );
    return cancel.isCancelled
        ? const []
        : results.whereType<RedisKey>().toList();
  }

  Future<RedisKey?> _describe(
    String path,
    int index,
    String key,
    CancelToken cancel,
  ) async {
    final type = await _gateway.type(path, index, key);
    if (cancel.isCancelled) return null;
    final seconds = await _gateway.ttl(path, index, key);
    if (cancel.isCancelled) return null;
    final data = await _gateway.readValue(path, index, key, type);
    if (cancel.isCancelled) return null;
    return RedisKey(
      key: key,
      value: data.value,
      type: type,
      length: data.length,
      ttl: formatTtl(seconds),
      rawTtl: seconds,
    );
  }

  Future<String> preview(
    String path,
    int index,
    String key,
    String type,
  ) async {
    final data = await _gateway.readValue(path, index, key, type);
    if (type == 'string') return data.value;
    if (!const {'list', 'set', 'hash', 'zset'}.contains(type)) return '';
    if (data.length > 500) {
      return 'The data length (${data.length} items) exceeds the preview limit of 500 items. To ensure performance, the full data will not be displayed.';
    }
    final items = await _gateway.collectionItems(path, index, key, type);
    const encoder = JsonEncoder.withIndent('  ');
    return encoder.convert(switch (type) {
      'hash' => {
        for (var i = 0; i + 1 < items.length; i += 2) items[i]: items[i + 1],
      },
      'zset' => [
        for (var i = 0; i + 1 < items.length; i += 2)
          {'value': items[i], 'score': items[i + 1]},
      ],
      _ => items.where((s) => s.isNotEmpty).toList(),
    });
  }

  static String formatTtl(int seconds) {
    if (seconds == -1) return 'No limit';
    if (seconds == -2) return 'Expired';
    final h = seconds ~/ 3600;
    final m = (seconds % 3600) ~/ 60;
    final s = seconds % 60;
    if (h > 0) return '${h}h ${m}m ${s}s';
    if (m > 0) return '${m}m ${s}s';
    return '${s}s';
  }

  Future<void> _persist(String path, int index) async {
    try {
      await _gateway.saveInBackground(path, index);
    } catch (_) {
      // Best effort: the server's own save policy still applies.
    }
  }

  Future<void> setKey(
    String path,
    int index,
    String key,
    String value,
    int? ttl,
  ) async {
    await _gateway.set(path, index, key, value);
    if (ttl != null && ttl > 0) await _gateway.expire(path, index, key, ttl);
    await _persist(path, index);
  }

  Future<void> deleteKey(String path, int index, String key) async {
    await _gateway.delete(path, index, key);
    await _persist(path, index);
  }

  Future<void> clearDb(String path, int index) async {
    await _gateway.clear(path, index);
    await _persist(path, index);
  }
}
