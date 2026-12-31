import 'package:sqlite3/sqlite3.dart';

const sqliteSchemaVersion = 2;

void migrateSqliteV1ToV2(Database db) {
  db.execute(
    'ALTER TABLE tunnels ADD COLUMN force_http2 INTEGER NOT NULL DEFAULT 0',
  );
}

void createSqliteSchema(Database db, String defaultBaseDir) {
  db.execute('''
CREATE TABLE app_settings (
  id INTEGER PRIMARY KEY CHECK (id = 0),
  base_dir TEXT NOT NULL,
  site_template TEXT NOT NULL DEFAULT '[site-name].test',
  auto_create_site INTEGER NOT NULL DEFAULT 0,
  minimize_to_tray INTEGER NOT NULL DEFAULT 0,
  auto_start_with_windows INTEGER NOT NULL DEFAULT 0,
  is_ssl_installed INTEGER NOT NULL DEFAULT 0,
  allow_lan_access INTEGER NOT NULL DEFAULT 0,
  allow_insecure_ssl INTEGER NOT NULL DEFAULT 0,
  ngrok_default_token TEXT,
  cloudflare_default_token TEXT
);
CREATE TABLE installed_apps (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  app_id TEXT NOT NULL UNIQUE,
  app_name TEXT NOT NULL,
  location TEXT NOT NULL,
  status TEXT NOT NULL,
  version TEXT,
  installed_at INTEGER,
  exec_file_path TEXT,
  cli_file_path TEXT,
  added_to_path INTEGER NOT NULL DEFAULT 0,
  auto_start_service INTEGER NOT NULL DEFAULT 0,
  group_name TEXT,
  is_default INTEGER NOT NULL DEFAULT 0,
  extra_info_json TEXT
);
CREATE INDEX installed_apps_group ON installed_apps(group_name);
CREATE TABLE sites (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  domain TEXT NOT NULL UNIQUE,
  root_dir TEXT NOT NULL,
  site_type TEXT NOT NULL DEFAULT 'php',
  php_version TEXT,
  php_port INTEGER,
  proxy_target TEXT,
  command TEXT,
  port INTEGER,
  auto_start INTEGER NOT NULL DEFAULT 0,
  use_ssl INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER
);
CREATE INDEX sites_creation_order ON sites(created_at DESC, id DESC);
CREATE TABLE database_records (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  name TEXT NOT NULL UNIQUE,
  username TEXT NOT NULL,
  password TEXT NOT NULL,
  engine_app_id TEXT NOT NULL,
  note TEXT,
  created_at INTEGER NOT NULL
);
CREATE INDEX database_records_engine ON database_records(engine_app_id);
CREATE TABLE tunnels (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  name TEXT NOT NULL,
  provider TEXT NOT NULL,
  target_type TEXT NOT NULL,
  target_site_domain TEXT,
  target_port INTEGER NOT NULL DEFAULT 80,
  auth_token TEXT,
  custom_domain TEXT,
  auto_start INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER,
  last_active_at INTEGER,
  force_http2 INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX tunnels_provider ON tunnels(provider);
CREATE TABLE cron_jobs (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  name TEXT NOT NULL UNIQUE,
  schedule TEXT NOT NULL,
  command TEXT NOT NULL,
  working_dir TEXT NOT NULL DEFAULT '',
  enabled INTEGER NOT NULL DEFAULT 1,
  last_run_at INTEGER,
  last_status TEXT,
  last_exit_code INTEGER,
  created_at INTEGER
);
CREATE TABLE supervisor_programs (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  name TEXT NOT NULL UNIQUE,
  command TEXT NOT NULL,
  working_dir TEXT NOT NULL DEFAULT '',
  environment_json TEXT NOT NULL DEFAULT '{}',
  auto_start INTEGER NOT NULL DEFAULT 0,
  auto_restart INTEGER NOT NULL DEFAULT 1,
  max_restarts INTEGER NOT NULL DEFAULT 5,
  restart_window_seconds INTEGER NOT NULL DEFAULT 60,
  restart_delay_seconds INTEGER NOT NULL DEFAULT 2,
  enabled INTEGER NOT NULL DEFAULT 1,
  created_at INTEGER
);
''');
  db.execute('INSERT INTO app_settings (id, base_dir) VALUES (0, ?)', [
    defaultBaseDir,
  ]);
}
