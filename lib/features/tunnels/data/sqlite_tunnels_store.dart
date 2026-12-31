import 'package:sqlite3/sqlite3.dart';

import '../../../core/database/app_database.dart';
import '../../../core/database/sqlite_values.dart';
import '../domain/tunnel_model.dart';
import '../domain/tunnel_store.dart';

final class SqliteTunnelsStore implements TunnelStore {
  final AppDatabase _db;

  SqliteTunnelsStore(this._db);

  List<TunnelModel> list() =>
      _db.select('SELECT * FROM tunnels ORDER BY id').map(_decode).toList();

  @override
  Stream<List<TunnelModel>> watch() => _db.watch('tunnels', list);

  @override
  List<TunnelModel> listAutoStart() => _db
      .select('SELECT * FROM tunnels WHERE auto_start = 1 ORDER BY id')
      .map(_decode)
      .toList();

  TunnelModel? get(int id) => _db
      .select('SELECT * FROM tunnels WHERE id = ?', [id])
      .map(_decode)
      .firstOrNull;

  @override
  TunnelModel save(TunnelModel tunnel) => _db.write(() {
    final values = [
      tunnel.name,
      tunnel.provider,
      tunnel.targetType,
      tunnel.targetSiteDomain,
      tunnel.targetPort,
      tunnel.authToken,
      tunnel.customDomain,
      sqliteBool(tunnel.autoStart),
      sqliteBool(tunnel.forceHttp2),
      sqliteTime(tunnel.createdAt),
      sqliteTime(tunnel.lastActiveAt),
    ];
    final rows = tunnel.id == 0
        ? _db.select('''
INSERT INTO tunnels (name, provider, target_type, target_site_domain, target_port,
  auth_token, custom_domain, auto_start, force_http2, created_at, last_active_at)
VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) RETURNING *
''', values)
        : _db.select(
            '''
UPDATE tunnels SET name = ?, provider = ?, target_type = ?, target_site_domain = ?,
  target_port = ?, auth_token = ?, custom_domain = ?, auto_start = ?,
  force_http2 = ?, created_at = ?, last_active_at = ? WHERE id = ? RETURNING *
''',
            [...values, tunnel.id],
          );
    if (rows.isEmpty) throw StateError('Tunnel no longer exists');
    return _decode(rows.single);
  });

  @override
  void delete(int id) => _db.write(() {
    _db.execute('DELETE FROM tunnels WHERE id = ?', [id]);
  });

  static TunnelModel _decode(Row row) => TunnelModel(
    id: row['id'] as int,
    name: row['name'] as String,
    provider: row['provider'] as String,
    targetType: row['target_type'] as String,
    targetSiteDomain: row['target_site_domain'] as String?,
    targetPort: row['target_port'] as int,
    authToken: row['auth_token'] as String?,
    customDomain: row['custom_domain'] as String?,
    autoStart: row['auto_start'] == 1,
    forceHttp2: row['force_http2'] == 1,
    createdAt: modelTime(row['created_at'] as int?),
    lastActiveAt: modelTime(row['last_active_at'] as int?),
  );
}
