import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/config/app_config.dart';
import '../domain/database_record.dart';
import '../domain/database_engine.dart';
import '../domain/database_policy.dart';

typedef DatabaseProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments, {
  Map<String, String>? environment,
});

final class DatabaseEngineCli implements DatabaseEngine {
  DatabaseEngineCli({
    this._run = Process.run,
    bool Function(String)? exists,
    this._postgresPassword = readPostgresPassword,
  }) : _exists = exists ?? ((path) => File(path).existsSync());
  final DatabaseProcessRunner _run;
  final bool Function(String) _exists;
  final Future<String> Function(String, DatabaseTarget) _postgresPassword;

  @override
  Future<List<String>> discover(DatabaseTarget app) async {
    final cliPath = app.cliFilePath;
    if (cliPath == null || !_exists(cliPath)) {
      throw Exception('Database CLI not found at $cliPath');
    }

    List<String> actualNames = [];
    if (app.appId.contains('mysql') || app.appId.contains('mariadb')) {
      actualNames = await _getMysqlNames(cliPath);
    } else if (app.appId.contains('mongodb')) {
      actualNames = await _getMongoNames(cliPath);
    } else if (app.appId.contains('redis')) {
      actualNames = await _getRedisNames(cliPath);
    } else if (app.appId.contains('postgresql')) {
      actualNames = await _getPostgresNames(cliPath, app);
    }
    return actualNames;
  }

  @override
  Future<void> create(
    DatabaseTarget app,
    String name,
    String user,
    String password,
  ) async {
    final cliPath = app.cliFilePath;
    if (cliPath == null || !_exists(cliPath)) {
      throw Exception('CLI not found');
    }

    // Reject injection before any value reaches the server: identifiers must
    // match the portable charset, and passwords are escaped for SQL literals.
    DatabasePolicy.validateIdentifier(name, field: 'Database name');
    DatabasePolicy.validateIdentifier(user, field: 'Username');
    final safePassword = DatabasePolicy.escapeSqlPassword(password);

    if (app.appId.contains('mysql') || app.appId.contains('mariadb')) {
      // 1. Create Database
      final createDb = await _run(cliPath, [
        '-u',
        'root',
        '-e',
        'CREATE DATABASE `$name`;',
      ]);
      if (createDb.exitCode != 0) {
        throw Exception('Create DB error: ${createDb.stderr}');
      }

      // 2. Create User if not exists and Grant Permissions
      // We use a single command block to handle user logic
      final sql =
          """
        CREATE USER IF NOT EXISTS '$user'@'%' IDENTIFIED BY '$safePassword';
        GRANT ALL PRIVILEGES ON `$name`.* TO '$user'@'%';
        FLUSH PRIVILEGES;
      """;

      final grantRes = await _run(cliPath, ['-u', 'root', '-e', sql]);
      if (grantRes.exitCode != 0) {
        // The database was already created on the server; drop it so we don't
        // leave an orphan the app has no record of and the user can't retry
        // cleanly (CREATE DATABASE would then fail with "already exists").
        await _safeDropDatabase(cliPath, name, isPostgres: false, app: app);
        throw Exception('Grant error: ${grantRes.stderr}');
      }
    } else if (app.appId.contains('postgresql')) {
      // 1. Create Database
      final createDb = await _runPostgres(cliPath, [
        '-U',
        'postgres',
        '-c',
        'CREATE DATABASE "$name";',
      ], app);
      if (createDb.exitCode != 0) {
        throw Exception('Create DB error: ${createDb.stderr}');
      }

      // Create the role and transfer ownership in a single transaction. On
      // PostgreSQL 15+, the default public schema belongs to pg_database_owner;
      // a database-level GRANT alone does not let the role create tables there.
      final ownerRes = await _runPostgres(cliPath, [
        '-U',
        'postgres',
        '-c',
        'CREATE USER "$user" WITH PASSWORD \'$safePassword\'; '
            'ALTER DATABASE "$name" OWNER TO "$user";',
      ], app);
      if (ownerRes.exitCode != 0) {
        // The role creation rolls back with the failed ownership transfer;
        // CREATE DATABASE ran separately and needs explicit cleanup.
        await _safeDropDatabase(cliPath, name, isPostgres: true, app: app);
        throw Exception(
          'Create PostgreSQL database user error: ${ownerRes.stderr}',
        );
      }
    } else {
      throw Exception('Engine ${app.appId} not supported for creation yet');
    }
  }

  @override
  Future<bool> rename(
    DatabaseTarget app,
    String oldUser,
    String newUser,
  ) async {
    final cliPath = app.cliFilePath;
    if (cliPath == null || !_exists(cliPath)) {
      throw Exception('CLI not found');
    }

    DatabasePolicy.validateIdentifier(newUser, field: 'Username');
    final isPostgres = app.appId.contains('postgresql');
    final renameSql = renameUserSql(
      oldUser: oldUser,
      newUser: newUser,
      isPostgres: isPostgres,
    );
    if (renameSql != null) {
      if (!isPostgres) {
        final res = await _run(cliPath, ['-u', 'root', '-e', renameSql]);
        if (res.exitCode != 0) {
          throw Exception('Rename user error: ${res.stderr}');
        }
      } else {
        final res = await _runPostgres(cliPath, [
          '-U',
          'postgres',
          '-c',
          renameSql,
        ], app);
        if (res.exitCode != 0) {
          throw Exception('Rename user error: ${res.stderr}');
        }
      }
      return true;
    }
    return false;
  }

  @override
  Future<void> changePassword(
    DatabaseTarget app,
    String newUser,
    String newPassword,
  ) async {
    final cliPath = app.cliFilePath;
    if (cliPath == null) throw Exception('CLI not found');
    DatabasePolicy.validateIdentifier(newUser, field: 'Username');
    final safeNewPassword = DatabasePolicy.escapeSqlPassword(newPassword);
    if (app.appId.contains('mysql') || app.appId.contains('mariadb')) {
      if (newPassword.isNotEmpty) {
        final sql =
            "ALTER USER '$newUser'@'%' IDENTIFIED BY '$safeNewPassword'; FLUSH PRIVILEGES;";
        final res = await _run(cliPath, ['-u', 'root', '-e', sql]);
        if (res.exitCode != 0) {
          // Password not changed on the server — do NOT persist newPassword
          // to SQLite; the record keeps the old (still-valid) password.
          throw Exception('Update password error: ${res.stderr}');
        }
      }
    } else if (app.appId.contains('postgresql')) {
      if (newPassword.isNotEmpty) {
        final sql = "ALTER USER \"$newUser\" WITH PASSWORD '$safeNewPassword';";
        final res = await _runPostgres(cliPath, [
          '-U',
          'postgres',
          '-c',
          sql,
        ], app);
        if (res.exitCode != 0) {
          throw Exception('Update password error: ${res.stderr}');
        }
      }
    }
  }

  @override
  Future<void> drop(DatabaseTarget app, DatabaseRecord record) async {
    final cliPath = app.cliFilePath;
    if (cliPath == null) throw Exception('CLI not found');

    // Records may predate validation; re-check before interpolation so a
    // malicious or malformed stored name/username can never reach the server.
    DatabasePolicy.validateIdentifier(record.name, field: 'Database name');
    final username = record.username;
    if (username.isNotEmpty && username != 'root' && username != 'postgres') {
      DatabasePolicy.validateIdentifier(username, field: 'Username');
    }

    // 1. Run CLI Command
    if (app.appId.contains('mysql') || app.appId.contains('mariadb')) {
      // Drop the database first
      final dropRes = await _run(cliPath, [
        '-u',
        'root',
        '-e',
        'DROP DATABASE `${record.name}`;',
      ]);
      if (dropFailed(dropRes)) {
        throw Exception(
          'Failed to drop database "${record.name}": ${dropRes.stderr}',
        );
      }

      // Drop the associated user if they only had access to this one database
      if (username.isNotEmpty && username != 'root') {
        await _dropUserIfExclusive(cliPath, username, record.name);
      }
    } else if (app.appId.contains('postgresql')) {
      // Drop the database first
      final dropRes = await _runPostgres(cliPath, [
        '-U',
        'postgres',
        '-c',
        'DROP DATABASE IF EXISTS "${record.name}";',
      ], app);
      if (dropFailed(dropRes)) {
        throw Exception(
          'Failed to drop database "${record.name}": ${dropRes.stderr}',
        );
      }

      // Drop the associated user
      if (username.isNotEmpty && username != 'postgres') {
        await _runPostgres(cliPath, [
          '-U',
          'postgres',
          '-c',
          'DROP USER IF EXISTS "$username";',
        ], app);
      }
    } else if (app.appId.contains('redis')) {
      // Extract DB index from name (e.g., "db0" -> "0"). Strip a leading
      // "db" prefix only, and require a numeric index in [0, 15] so we never
      // pass a garbage token to redis-cli or flush the wrong database.
      final dbIndex = DatabasePolicy.redisDbIndex(record.name);
      if (dbIndex == null) {
        throw Exception(
          'Cannot delete Redis record "${record.name}": name does not encode '
          'a valid database index (db0..db15).',
        );
      }
      final flushRes = await _run(cliPath, [
        '-n',
        dbIndex.toString(),
        'FLUSHDB',
      ]);
      if (dropFailed(flushRes)) {
        throw Exception(
          'Failed to flush Redis DB ${record.name}: ${flushRes.stderr}',
        );
      }
    }
  }

  /// Best-effort DROP DATABASE used to roll back a database that was created
  /// on the server but whose user/grant step failed in [create]. Errors
  /// are swallowed (and logged via the thrown context) so the original
  /// failure is what propagates — we only want to avoid leaving an orphan.
  Future<void> _safeDropDatabase(
    String cliPath,
    String name, {
    required bool isPostgres,
    required DatabaseTarget app,
  }) async {
    try {
      if (isPostgres) {
        await _runPostgres(cliPath, [
          '-U',
          'postgres',
          '-c',
          'DROP DATABASE IF EXISTS "$name";',
        ], app);
      } else {
        await _run(cliPath, [
          '-u',
          'root',
          '-e',
          'DROP DATABASE IF EXISTS `$name`;',
        ]);
      }
    } catch (_) {
      // Best-effort rollback; the original error is what matters.
    }
  }

  /// Drops a MySQL/MariaDB user if they only have GRANT on [dbName] and nothing else.
  Future<void> _dropUserIfExclusive(
    String cliPath,
    String username,
    String dbName,
  ) async {
    DatabasePolicy.validateIdentifier(username, field: 'Username');
    DatabasePolicy.validateIdentifier(dbName, field: 'Database name');
    // SHOW GRANTS returns lines like:
    //   GRANT ALL PRIVILEGES ON `mydb`.* TO 'user'@'%'
    //   GRANT USAGE ON *.* TO 'user'@'%'   <- baseline, always present
    final grantsRes = await _run(cliPath, [
      '-u',
      'root',
      '-se',
      "SHOW GRANTS FOR '$username'@'%';",
    ]);
    if (grantsRes.exitCode != 0) return; // user may not exist

    final grants = grantsRes.stdout
        .toString()
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        // Exclude the baseline USAGE ON *.* grant that every user has
        .where((l) => !RegExp(r"^GRANT USAGE ON \*\.\*").hasMatch(l))
        .toList();

    // Check if the only remaining grant is for our database. Use an exact
    // identifier match rather than a substring test: a substring check would
    // wrongly treat a grant on `mydb_archive` as a grant on `mydb`, causing
    // us to drop a user that still has access to another database.
    // An empty result (including USAGE alone) does not establish ownership.
    final onlyThisDb =
        grants.isNotEmpty &&
        grants.every((g) => DatabasePolicy.grantIsForDatabase(g, dbName));

    if (onlyThisDb) {
      await _run(cliPath, [
        '-u',
        'root',
        '-e',
        "DROP USER IF EXISTS '$username'@'%'; FLUSH PRIVILEGES;",
      ]);
    }
  }

  Future<List<String>> _getMysqlNames(String cliPath) async {
    final result = await _run(cliPath, ['-u', 'root', '-e', 'SHOW DATABASES;']);
    if (result.exitCode != 0) return [];

    final lines = result.stdout.toString().split('\n');
    return lines
        .skip(1)
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        // Never surface MySQL system schemas as user-managed databases — they
        // would otherwise appear in the UI and be deletable.
        .where(
          (l) => !DatabasePolicy.mysqlSystemSchemas.contains(l.toLowerCase()),
        )
        .toList();
  }

  Future<List<String>> _getMongoNames(String cliPath) async {
    // Basic placeholder
    return ['admin', 'config', 'local'];
  }

  Future<List<String>> _getRedisNames(String cliPath) async {
    final result = await _run(cliPath, ['INFO', 'keyspace']);
    if (result.exitCode != 0) {
      // If server is not running or other error, return default 0-15
      return List.generate(16, (i) => 'db$i');
    }

    final List<String> dbs = [];
    // Standard Redis has 16 DBs, let's just return all of them
    for (int i = 0; i < 16; i++) {
      dbs.add('db$i');
    }
    return dbs;
  }

  /// Formats command-line arguments for PostgreSQL CLI (`psql`).
  /// On Linux, adds `-h /tmp` to connect to the Unix domain socket in `/tmp`,
  /// matching the isolated runtime socket directory and avoiding permission
  /// errors on `/var/run/postgresql`.
  static List<String> postgresCliArgs(
    List<String> specificArgs, {
    bool? isLinux,
  }) {
    final onLinux = isLinux ?? Platform.isLinux;
    return [
      if (onLinux) ...['-h', '/tmp'],
      ...specificArgs,
    ];
  }

  /// Resolves the superuser (`postgres`) password that initdb wrote to
  /// `<dataDir>/postgres-password.txt` when the cluster was initialized
  /// (`-A scram-sha-256 --pwfile=...`). psql needs this via the `PGPASSWORD`
  /// env var even for socket connections, because scram auth rejects an empty
  /// password with `fe_sendauth: no password supplied`.
  ///
  /// Lookup order:
  /// 1. `AppConfig.dataDir/<appId>-<installedVersion>/postgres-password.txt`
  /// 2. walk up from `cliPath`'s directory tree for the same file (covers
  ///    installs where the cluster data dir is the binary's parent).
  static Future<String> readPostgresPassword(
    String cliPath,
    DatabaseTarget app,
  ) async {
    final candidates = <String>[];
    final version = app.installedVersion;
    if (version != null && version.isNotEmpty) {
      candidates.add(
        p.join(
          AppConfig.dataDir,
          '${app.appId}-$version',
          'postgres-password.txt',
        ),
      );
    }
    // Walk up from the CLI binary (e.g. <install>/bin/psql) looking for the
    // password file in any ancestor directory.
    var dir = p.dirname(cliPath);
    for (var i = 0; i < 6; i++) {
      candidates.add(p.join(dir, 'postgres-password.txt'));
      final parent = p.dirname(dir);
      if (parent == dir) break;
      dir = parent;
    }

    for (final path in candidates) {
      final file = File(path);
      if (await file.exists()) {
        final contents = await file.readAsString();
        return contents.trim();
      }
    }
    // No password file found — return empty so callers still attempt the
    // connection (e.g. if the cluster was initialized with trust auth).
    return '';
  }

  /// Runs a `psql` command with the superuser password injected as
  /// `PGPASSWORD`, since the Postgres cluster uses scram-sha-256 auth. Without
  /// this, socket connections fail with `fe_sendauth: no password supplied`.
  Future<ProcessResult> _runPostgres(
    String cliPath,
    List<String> specificArgs,
    DatabaseTarget app, {
    bool? isLinux,
  }) async {
    final password = await _postgresPassword(cliPath, app);
    return _run(
      cliPath,
      postgresCliArgs(specificArgs, isLinux: isLinux),
      environment: {'PGPASSWORD': password},
    );
  }

  Future<List<String>> _getPostgresNames(
    String cliPath,
    DatabaseTarget app,
  ) async {
    final result = await _runPostgres(cliPath, [
      '-U', 'postgres',
      '-l', // list databases
      '-t', // tuples only
    ], app);
    if (result.exitCode != 0) return [];

    final lines = result.stdout.toString().split('\n');
    return lines
        .map((l) => l.trim().split('|')[0].trim())
        .where((l) => l.isNotEmpty && l != 'template0' && l != 'template1')
        .toList();
  }

  /// Returns true when a DROP/FLUSH CLI result indicates the server-side
  /// operation did not succeed. Used by [drop] to decide whether to
  /// remove the SQLite record: we only drop the record when the server actually
  /// dropped the database, otherwise the user would lose tracking of a DB
  /// that still lives on the server.
  static bool dropFailed(ProcessResult res) => res.exitCode != 0;

  /// Builds the SQL to rename a database user. Returns `null` when
  /// [oldUser] equals [newUser] — in that case there is nothing to rename and
  /// the caller must skip the statement entirely (running RENAME with the same
  /// name is harmless on MySQL but is an error on Postgres, and we want one
  /// code path). Both names are validated as identifiers first, so a stored
  /// username that predates validation can never reach the server here either.
  static String? renameUserSql({
    required String oldUser,
    required String newUser,
    required bool isPostgres,
  }) {
    DatabasePolicy.validateIdentifier(oldUser, field: 'Old username');
    DatabasePolicy.validateIdentifier(newUser, field: 'New username');
    if (oldUser == newUser) return null;
    if (isPostgres) {
      return 'ALTER ROLE "$oldUser" RENAME TO "$newUser";';
    }
    return "RENAME USER '$oldUser'@'%' TO '$newUser'@'%';";
  }
}
