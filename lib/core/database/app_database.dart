import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'sqlite_schema.dart';

enum DatabaseOpenFailure { unavailable, busy, corrupt, unsupportedSchema }

/// Safe to report without exposing SQL parameters or stored values.
final class DatabaseOpenException implements Exception {
  final DatabaseOpenFailure reason;
  final int? schemaVersion;

  const DatabaseOpenException(this.reason, {this.schemaVersion});

  @override
  String toString() => 'Database open failed: ${reason.name}';
}

/// SQLite errors can include bound values; retain only the numeric code.
final class DatabaseQueryException implements Exception {
  final int code;

  const DatabaseQueryException(this.code);

  @override
  String toString() => 'SQLite operation failed (code $code)';
}

final class AppDatabase {
  static const filename = 'devstack.sqlite3';
  final Database connection;
  bool _closed = false;
  final _changes = StreamController<Set<String>>.broadcast(sync: true);
  late final StreamSubscription<SqliteUpdate> _updates;
  Set<String>? _pendingChanges;

  AppDatabase._(this.connection) {
    _updates = connection.updatesSync.listen((update) {
      _pendingChanges?.add(update.tableName);
    });
  }

  /// Captures each snapshot synchronously at commit, but delivers it later.
  Stream<T> watch<T>(String table, T Function() read) => Stream.multi((sink) {
    if (_closed) {
      sink.close();
      return;
    }
    void snapshot() {
      try {
        sink.add(read());
      } catch (error, stack) {
        sink.addError(error, stack);
      }
    }

    final subscription = _changes.stream.listen((tables) {
      if (tables.contains(table)) snapshot();
    }, onDone: sink.close);
    sink.onCancel = subscription.cancel;
    snapshot();
  });

  static AppDatabase open({
    required Directory supportDirectory,
    required String defaultBaseDir,
  }) => _open(() {
    supportDirectory.createSync(recursive: true);
    return sqlite3.open(p.join(supportDirectory.path, filename));
  }, defaultBaseDir);

  static AppDatabase openInMemory({required String defaultBaseDir}) =>
      _open(sqlite3.openInMemory, defaultBaseDir);

  static AppDatabase _open(
    Database Function() openConnection,
    String defaultBaseDir,
  ) {
    AppDatabase? opened;
    try {
      final database = opened = AppDatabase._(openConnection());
      final db = database.connection;
      db.execute('PRAGMA busy_timeout = 500');
      database.write(() {
        final version = db.select('PRAGMA user_version').single.values.single;
        switch (version) {
          case 0:
            createSqliteSchema(db, defaultBaseDir);
          case 1:
            migrateSqliteV1ToV2(db);
          case sqliteSchemaVersion:
            return;
          default:
            throw DatabaseOpenException(
              DatabaseOpenFailure.unsupportedSchema,
              schemaVersion: version as int,
            );
        }
        db.execute('PRAGMA user_version = $sqliteSchemaVersion');
      });
      return database;
    } on SqliteException catch (error) {
      opened?.close();
      throw DatabaseOpenException(switch (error.resultCode) {
        5 || 6 => DatabaseOpenFailure.busy,
        11 || 26 => DatabaseOpenFailure.corrupt,
        _ => DatabaseOpenFailure.unavailable,
      });
    } on FileSystemException {
      opened?.close();
      throw const DatabaseOpenException(DatabaseOpenFailure.unavailable);
    } catch (_) {
      opened?.close();
      rethrow;
    }
  }

  ResultSet select(String sql, [List<Object?> args = const []]) {
    try {
      return connection.select(sql, args);
    } on SqliteException catch (error) {
      throw DatabaseQueryException(error.extendedResultCode);
    }
  }

  /// Returns the number of rows affected by a write statement.
  int execute(String sql, [List<Object?> args = const []]) {
    try {
      connection.execute(sql, args);
      return connection.updatedRows;
    } on SqliteException catch (error) {
      throw DatabaseQueryException(error.extendedResultCode);
    }
  }

  /// No asynchronous work may be started within a SQLite transaction.
  T write<T>(T Function() operation) {
    connection.execute('BEGIN IMMEDIATE');
    final changes = _pendingChanges = {};
    final T result;
    try {
      result = operation();
      if (result is Future) throw ArgumentError('Expected a synchronous write');
      connection.execute('COMMIT');
    } catch (_) {
      if (!connection.autocommit) connection.execute('ROLLBACK');
      rethrow;
    } finally {
      _pendingChanges = null;
    }
    if (changes.isNotEmpty) _changes.add(changes);
    return result;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    unawaited(_updates.cancel());
    unawaited(_changes.close());
    connection.close();
  }
}
