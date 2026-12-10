import 'package:dev_stack/features/sites/domain/site_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/features/sites/data/sqlite_sites_store.dart';

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
    addTearDown(db.close);
  });

  group('SiteModel auto-increment persistence', () {
    test('creating multiple sites with autoIncrement assigns unique IDs', () {
      final site1 = SiteModel(
        domain: 'site1.test',
        rootDir: 'C:\\sites\\site1',
      );
      final site2 = SiteModel(
        domain: 'site2.test',
        rootDir: 'C:\\sites\\site2',
      );

      SqliteSitesStore(db).insert(site1);
      SqliteSitesStore(db).insert(site2);

      final all = SqliteSitesStore(db).list();
      expect(all.length, equals(2));
      expect(
        all.map((s) => s.domain).toSet(),
        containsAll(['site1.test', 'site2.test']),
      );
      expect(all.map((s) => s.id).toSet().length, equals(2));
    });
  });
}
