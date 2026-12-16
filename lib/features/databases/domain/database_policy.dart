abstract final class DatabasePolicy {
  /// Validates a database name or username before it is interpolated into a
  /// SQL identifier. Accepts only the portable identifier charset (letters,
  /// digits, underscore) and a sane length, so a stray quote or semicolon can
  /// never reach the server. Callers that need `$` should keep it in the
  /// name field's UI validator only — we reject it here to stay MySQL/Postgres
  /// portable and avoid backtick/quote-escaping pitfalls entirely.
  static String validateIdentifier(
    String value, {
    String field = 'Identifier',
  }) {
    if (value.isEmpty) {
      throw ArgumentError('$field must not be empty');
    }
    if (value.length > 63) {
      throw ArgumentError('$field is too long (max 63 characters)');
    }
    if (!RegExp(r'^[A-Za-z][A-Za-z0-9_]*$').hasMatch(value)) {
      throw ArgumentError(
        '$field may only contain letters, digits, and underscores, and must '
        'start with a letter',
      );
    }
    return value;
  }

  /// Escapes a password for safe interpolation into a single-quoted SQL string
  /// literal (MySQL/MariaDB ``IDENTIFIED BY '...'`` and Postgres ``WITH
  /// PASSWORD '...'``). Doubling the quote is the SQL-standard escape; this
  /// keeps the value inside the literal so it cannot terminate the statement.
  /// Backslashes are also escaped to prevent MySQL's ``\`` escape sequences
  /// from breaking out.
  static String escapeSqlPassword(String value) {
    var escaped = value.replaceAll('\\', '\\\\').replaceAll("'", "''");
    return escaped;
  }

  /// Parses a Redis DB index from a record name such as `db0` (-> 0).
  /// Only a leading `db` prefix is stripped (NOT every occurrence, so `dbbody`
  /// is rejected rather than becoming `ody`), and the remainder must be a
  /// non-negative integer in the Redis DB range [0, 15]. Returns null if the
  /// name cannot be parsed, so the caller can refuse to FLUSHDB a garbage
  /// index rather than wiping the wrong database.
  static int? redisDbIndex(String name) {
    var s = name;
    if (s.toLowerCase().startsWith('db')) {
      s = s.substring(2);
    }
    final idx = int.tryParse(s);
    if (idx == null || idx < 0 || idx > 15) return null;
    return idx;
  }

  /// MySQL/MariaDB system schemas that must never be presented as
  /// user-managed databases (they would be offered for deletion in the UI
  /// otherwise). Unmodifiable so callers can't accidentally mutate it.
  static final Set<String> mysqlSystemSchemas = const {
    'mysql',
    'sys',
    'information_schema',
    'performance_schema',
  };

  /// Returns true if a `SHOW GRANTS` line grants privileges specifically on
  /// [dbName] (matching the whole identifier, not a substring). Handles both
  /// backtick-quoted (`` `mydb`.* ``) and unquoted (`` mydb.* ``) MySQL output.
  /// A grant on `mydb_archive` is correctly rejected when [dbName] is `mydb`,
  /// which the old `g.contains('`$dbName`')` substring check got wrong.
  static bool grantIsForDatabase(String grantLine, String dbName) {
    final escaped = RegExp.escape(dbName);
    // `ON <db>.*` where <db> may be wrapped in backticks. Anchored with \b so
    // `mydb` doesn't match inside `mydb_archive`.
    final re = RegExp(
      r'ON\s+`?'
      '$escaped'
      r'`?\s*\.\*',
    );
    return re.hasMatch(grantLine);
  }
}
