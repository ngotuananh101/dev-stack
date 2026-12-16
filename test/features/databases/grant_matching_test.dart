import 'package:dev_stack/features/databases/domain/database_policy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('DatabasePolicy.mysqlSystemSchemas', () {
    test('contains the four MySQL system schemas', () {
      expect(DatabasePolicy.mysqlSystemSchemas, contains('mysql'));
      expect(DatabasePolicy.mysqlSystemSchemas, contains('sys'));
      expect(DatabasePolicy.mysqlSystemSchemas, contains('information_schema'));
      expect(DatabasePolicy.mysqlSystemSchemas, contains('performance_schema'));
    });

    test('is unmodifiable', () {
      expect(
        () => DatabasePolicy.mysqlSystemSchemas.add('x'),
        throwsA(isA<Error>()),
      );
    });
  });

  group('DatabasePolicy.grantIsForDatabase', () {
    test('matches a backticked db grant exactly', () {
      expect(
        DatabasePolicy.grantIsForDatabase(
          "GRANT ALL PRIVILEGES ON `mydb`.* TO 'user'@'%'",
          'mydb',
        ),
        isTrue,
      );
    });

    test('matches an unquoted db grant exactly', () {
      expect(
        DatabasePolicy.grantIsForDatabase(
          "GRANT ALL PRIVILEGES ON mydb.* TO 'user'@'%'",
          'mydb',
        ),
        isTrue,
      );
    });

    test(
      'does NOT match a superstring database name (mydb vs mydb_archive)',
      () {
        // A grant on `mydb_archive` must not be treated as a grant on `mydb`.
        expect(
          DatabasePolicy.grantIsForDatabase(
            "GRANT ALL PRIVILEGES ON `mydb_archive`.* TO 'user'@'%'",
            'mydb',
          ),
          isFalse,
        );
        expect(
          DatabasePolicy.grantIsForDatabase(
            "GRANT ALL PRIVILEGES ON mydb_archive.* TO 'user'@'%'",
            'mydb',
          ),
          isFalse,
        );
      },
    );

    test('does NOT match an unrelated grant', () {
      expect(
        DatabasePolicy.grantIsForDatabase(
          "GRANT ALL PRIVILEGES ON `other`.* TO 'user'@'%'",
          'mydb',
        ),
        isFalse,
      );
    });
  });
}
