import 'dart:io';

import '../domain/redis_gateway.dart';

typedef RedisProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

final class RedisCli implements RedisGateway {
  RedisCli({this._run = Process.run});
  final RedisProcessRunner _run;

  Future<ProcessResult> _command(String path, int index, List<String> args) =>
      _run(path, ['-n', '$index', ...args]);

  @override
  Future<RedisScanPage> scan(
    String path,
    int index,
    String cursor,
    String pattern,
    int count,
  ) async {
    final result = await _command(path, index, [
      'SCAN',
      cursor,
      'MATCH',
      pattern,
      'COUNT',
      '$count',
    ]);
    if (result.exitCode != 0) {
      throw Exception(
        'Could not connect to Redis. Please ensure the service is running.\n${result.stderr}',
      );
    }
    final lines = result.stdout
        .toString()
        .split('\n')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (lines.isEmpty) return (cursor: '0', keys: <String>[]);
    return (cursor: lines.first, keys: lines.sublist(1));
  }

  Future<String> _scalar(
    String path,
    int index,
    String command,
    String key,
  ) async {
    final result = await _command(path, index, [command, key]);
    return result.stdout.toString().trim();
  }

  @override
  Future<String> type(String path, int index, String key) =>
      _scalar(path, index, 'TYPE', key);

  @override
  Future<int> ttl(String path, int index, String key) async =>
      int.tryParse(await _scalar(path, index, 'TTL', key)) ?? -1;

  @override
  Future<RedisValue> readValue(
    String path,
    int index,
    String key,
    String type,
  ) async {
    if (type == 'string') {
      final value = await _scalar(path, index, 'GET', key);
      return (value: value, length: value.length);
    }
    final command = switch (type) {
      'list' => 'LLEN',
      'set' => 'SCARD',
      'hash' => 'HLEN',
      'zset' => 'ZCARD',
      _ => null,
    };
    final length = command == null
        ? 0
        : int.tryParse(await _scalar(path, index, command, key)) ?? 0;
    return (value: '[$type data]', length: length);
  }

  @override
  Future<List<String>> collectionItems(
    String path,
    int index,
    String key,
    String type,
  ) async {
    final args = switch (type) {
      'list' => ['LRANGE', key, '0', '-1'],
      'set' => ['SMEMBERS', key],
      'hash' => ['HGETALL', key],
      'zset' => ['ZRANGE', key, '0', '-1', 'WITHSCORES'],
      _ => throw ArgumentError.value(type, 'type'),
    };
    final result = await _command(path, index, args);
    return result.stdout
        .toString()
        .trim()
        .split('\n')
        .map((s) => s.trim())
        .toList();
  }

  @override
  Future<bool> exists(String path, int index, String key) async =>
      await _scalar(path, index, 'EXISTS', key) == '1';

  @override
  Future<void> set(String path, int index, String key, String value) =>
      _command(path, index, ['SET', key, value]);

  @override
  Future<void> expire(String path, int index, String key, int seconds) =>
      _command(path, index, ['EXPIRE', key, '$seconds']);

  @override
  Future<void> delete(String path, int index, String key) =>
      _command(path, index, ['DEL', key]);

  @override
  Future<void> clear(String path, int index) =>
      _command(path, index, ['FLUSHDB']);

  @override
  Future<void> saveInBackground(String path, int index) =>
      _command(path, index, ['BGSAVE']);

  @override
  Future<Map<int, int>> stats(String path) async {
    final result = await _run(path, ['INFO', 'keyspace']);
    if (result.exitCode != 0) return {};
    final stats = <int, int>{};
    for (final line in result.stdout.toString().split('\n')) {
      if (!line.startsWith('db')) continue;
      final parts = line.split(':');
      if (parts.length < 2) continue;
      final index = int.tryParse(parts[0].substring(2)) ?? 0;
      final keyCountField = parts[1].split(',').first;
      stats[index] = int.tryParse(keyCountField.split('=').last) ?? 0;
    }
    return stats;
  }
}
