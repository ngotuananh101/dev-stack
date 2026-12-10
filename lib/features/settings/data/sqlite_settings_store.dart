import '../../../core/database/app_database.dart';
import '../../../core/database/sqlite_values.dart';
import '../domain/app_settings.dart';

final class SqliteSettingsStore {
  final AppDatabase _db;

  SqliteSettingsStore(this._db);

  AppSettings read() {
    final row = _db.select('SELECT * FROM app_settings WHERE id = 0').single;
    return AppSettings()
      ..baseDir = row['base_dir'] as String
      ..siteTemplate = row['site_template'] as String
      ..autoCreateSite = row['auto_create_site'] == 1
      ..minimizeToTray = row['minimize_to_tray'] == 1
      ..autoStartWithWindows = row['auto_start_with_windows'] == 1
      ..isSslInstalled = row['is_ssl_installed'] == 1
      ..allowLanAccess = row['allow_lan_access'] == 1
      ..allowInsecureSsl = row['allow_insecure_ssl'] == 1
      ..ngrokDefaultToken = row['ngrok_default_token'] as String?
      ..cloudflareDefaultToken = row['cloudflare_default_token'] as String?;
  }

  AppSettings save(AppSettings settings) => _db.write(() => _save(settings));

  AppSettings patch(AppSettings Function(AppSettings current) update) =>
      _db.write(() => _save(update(read())));

  AppSettings _save(AppSettings settings) {
    _db.execute(
      '''
UPDATE app_settings SET base_dir = ?, site_template = ?, auto_create_site = ?,
  minimize_to_tray = ?, auto_start_with_windows = ?, is_ssl_installed = ?,
  allow_lan_access = ?, allow_insecure_ssl = ?, ngrok_default_token = ?,
  cloudflare_default_token = ? WHERE id = 0
''',
      [
        settings.baseDir,
        settings.siteTemplate,
        sqliteBool(settings.autoCreateSite),
        sqliteBool(settings.minimizeToTray),
        sqliteBool(settings.autoStartWithWindows),
        sqliteBool(settings.isSslInstalled),
        sqliteBool(settings.allowLanAccess),
        sqliteBool(settings.allowInsecureSsl),
        settings.ngrokDefaultToken,
        settings.cloudflareDefaultToken,
      ],
    );
    return read();
  }
}
