import 'dart:io';

import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/core/database/sqlite_smoke_check.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test(
    'packaged smoke path verifies fresh and legacy profiles without services',
    () {
      final root = Directory.systemTemp.createTempSync('devstack-smoke-test-');
      addTearDown(() => root.deleteSync(recursive: true));
      runSqliteSmokeCheck(root);
      expect(
        File(p.join(root.path, 'fresh', AppDatabase.filename)).existsSync(),
        isTrue,
      );
      expect(
        File(p.join(root.path, 'legacy', 'default.isar')).readAsBytesSync(),
        [3, 1, 4],
      );
      final db = AppDatabase.open(
        supportDirectory: Directory(p.join(root.path, 'fresh')),
        defaultBaseDir: '/ignored',
      );
      addTearDown(db.close);
      expect(
        db.select('SELECT base_dir FROM app_settings').single['base_dir'],
        'smoke-persisted',
      );
    },
  );

  test('smoke check refuses a nonempty directory instead of altering it', () {
    final root = Directory.systemTemp.createTempSync('devstack-smoke-refuse-');
    addTearDown(() => root.deleteSync(recursive: true));
    final marker = File(p.join(root.path, 'marker'))..writeAsStringSync('keep');
    expect(() => runSqliteSmokeCheck(root), throwsStateError);
    expect(marker.readAsStringSync(), 'keep');
    expect(root.listSync().length, 1);
  });
}
