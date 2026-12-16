typedef RedisScanPage = ({String cursor, List<String> keys});
typedef RedisValue = ({String value, int length});

abstract interface class RedisGateway {
  Future<RedisScanPage> scan(
    String path,
    int index,
    String cursor,
    String pattern,
    int count,
  );
  Future<String> type(String path, int index, String key);
  Future<int> ttl(String path, int index, String key);
  Future<RedisValue> readValue(String path, int index, String key, String type);
  Future<List<String>> collectionItems(
    String path,
    int index,
    String key,
    String type,
  );
  Future<bool> exists(String path, int index, String key);
  Future<void> set(String path, int index, String key, String value);
  Future<void> expire(String path, int index, String key, int seconds);
  Future<void> delete(String path, int index, String key);
  Future<void> clear(String path, int index);
  Future<void> saveInBackground(String path, int index);
  Future<Map<int, int>> stats(String path);
}
