import 'package:sqlite3/sqlite3.dart';

import '../../../core/database/app_database.dart';
import '../../../core/database/sqlite_values.dart';
import '../domain/site_model.dart';
import '../domain/site_store.dart';

final class SqliteSitesStore implements SiteStore {
  final AppDatabase _db;

  SqliteSitesStore(this._db);

  @override
  List<SiteModel> list() => _db
      .select('SELECT * FROM sites ORDER BY created_at DESC, id DESC')
      .map(_decode)
      .toList();

  @override
  SiteModel? get(int id) => _db
      .select('SELECT * FROM sites WHERE id = ?', [id])
      .map(_decode)
      .firstOrNull;

  @override
  List<SiteModel> listAutoStartCli() => _db
      .select(
        "SELECT * FROM sites WHERE auto_start = 1 AND site_type = 'cli' ORDER BY id",
      )
      .map(_decode)
      .toList();

  @override
  SiteModel insert(SiteModel site) => _db.write(() => _insert(site));

  @override
  List<SiteModel> insertAll(List<SiteModel> sites) =>
      _db.write(() => sites.map(_insert).toList());

  SiteModel _insert(SiteModel site) => _decode(
    _db.select('''
INSERT INTO sites (domain, root_dir, site_type, php_version, php_port,
  proxy_target, command, port, auto_start, use_ssl, created_at)
VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) RETURNING *
''', _values(site)).single,
  );

  @override
  void update(SiteModel site) => _db.write(() {
    _db.execute(
      '''
UPDATE sites SET domain = ?, root_dir = ?, site_type = ?, php_version = ?,
  php_port = ?, proxy_target = ?, command = ?, port = ?, auto_start = ?,
  use_ssl = ?, created_at = ? WHERE id = ?
''',
      [..._values(site), site.id],
    );
  });

  @override
  void deleteAll(Iterable<int> ids) => _db.write(() {
    for (final id in ids) {
      _db.execute('DELETE FROM sites WHERE id = ?', [id]);
    }
  });

  /// Run inside the same transaction as the installed-app path rewrite.
  void rewritePaths(String Function(String) rewrite) {
    for (final site in list()) {
      final root = rewrite(site.rootDir);
      if (root != site.rootDir) {
        _db.execute('UPDATE sites SET root_dir = ? WHERE id = ?', [
          root,
          site.id,
        ]);
      }
    }
  }

  static List<Object?> _values(SiteModel site) => [
    site.domain,
    site.rootDir,
    site.siteType,
    site.phpVersion,
    site.phpPort,
    site.proxyTarget,
    site.command,
    site.port,
    sqliteBool(site.autoStart),
    sqliteBool(site.useSsl),
    sqliteTime(site.createdAt),
  ];

  static SiteModel _decode(Row row) => SiteModel(
    id: row['id'] as int,
    domain: row['domain'] as String,
    rootDir: row['root_dir'] as String,
    siteType: row['site_type'] as String,
    phpVersion: row['php_version'] as String?,
    phpPort: row['php_port'] as int?,
    proxyTarget: row['proxy_target'] as String?,
    command: row['command'] as String?,
    port: row['port'] as int?,
    autoStart: row['auto_start'] == 1,
    useSsl: row['use_ssl'] == 1,
    createdAt: modelTime(row['created_at']),
  );
}
