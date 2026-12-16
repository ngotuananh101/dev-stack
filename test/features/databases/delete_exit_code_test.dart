import 'dart:io';

import 'package:dev_stack/features/databases/domain/database_policy.dart';
import 'package:dev_stack/features/databases/data/database_engine_cli.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('DatabaseEngineCli.dropFailed', () {
    test('non-zero exit code is a failure', () {
      final res = ProcessResult(1, 1, '', 'ERROR 1010: database in use');
      expect(DatabaseEngineCli.dropFailed(res), isTrue);
    });

    test('zero exit code is success (keep going, remove the record)', () {
      final res = ProcessResult(1, 0, 'Query OK', '');
      expect(DatabaseEngineCli.dropFailed(res), isFalse);
    });

    test('empty stderr with non-zero code still counts as failure', () {
      final res = ProcessResult(1, 2, '', '');
      expect(DatabaseEngineCli.dropFailed(res), isTrue);
    });
  });

  group('DatabasePolicy.redisDbIndex', () {
    test('parses db0..db15', () {
      expect(DatabasePolicy.redisDbIndex('db0'), 0);
      expect(DatabasePolicy.redisDbIndex('db15'), 15);
    });

    test('strips only a leading db prefix (not every occurrence)', () {
      // "dbbody" must NOT become "ody"; it must be rejected entirely.
      expect(DatabasePolicy.redisDbIndex('dbbody'), isNull);
      // A name where "db" appears mid-string without the prefix is rejected.
      expect(DatabasePolicy.redisDbIndex('mydb0'), isNull);
    });

    test('rejects out-of-range and non-numeric', () {
      expect(DatabasePolicy.redisDbIndex('db16'), isNull);
      expect(DatabasePolicy.redisDbIndex('db-1'), isNull);
      expect(DatabasePolicy.redisDbIndex('dbabc'), isNull);
      expect(DatabasePolicy.redisDbIndex(''), isNull);
    });
  });
}
