import 'package:dev_stack/features/apps/application/app_version_lookup.dart';
import 'package:dev_stack/features/apps/domain/app_effects.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:flutter_test/flutter_test.dart';

/// Serves one catalog entry and records the requested ids.
class _FakeCatalog implements AppVersionCatalog {
  _FakeCatalog(this.app);

  AppModel? app;
  final List<String> requestedIds = [];

  @override
  Future<AppModel> findApp(String appId) async {
    requestedIds.add(appId);
    final found = app;
    if (found == null) throw Exception('App not found');
    return found;
  }
}

/// Scripted metadata effects: no network, no cache file, no clock.
class _FakeMetadata implements AppVersionMetadata {
  _FakeMetadata({
    this.schedule,
    this.scheduleFails = false,
    this.releaseLabels = const {},
    this.releaseFails = false,
  });

  Map<String, dynamic>? schedule;
  bool scheduleFails;
  Map<String, String> releaseLabels;
  bool releaseFails;
  int scheduleCalls = 0;
  int releaseCalls = 0;
  List<String> releaseVersions = const [];

  @override
  Future<Map<String, dynamic>?> nodeSchedule() async {
    scheduleCalls++;
    // The adapter contract swallows offline failures and reports null.
    if (scheduleFails) return null;
    return schedule;
  }

  @override
  Future<Map<String, String>> nodeReleaseLtsLabels(
    List<String> knownVersions,
  ) async {
    releaseCalls++;
    releaseVersions = knownVersions;
    // The adapter contract swallows offline failures and reports no labels.
    if (releaseFails) return const {};
    return releaseLabels;
  }
}

final DateTime _today = DateTime(2026, 8, 15);

AppModel _nodeApp({Map<String, dynamic> extraInfo = const {}}) {
  final app = AppModel(
    appId: 'nodejs',
    name: 'Node.js',
    categories: const ['runtime'],
    versions: const ['25.9.0', '24.15.0', '22.22.2'],
  );
  app.versionLinks = {'25.9.0': 'https://example.test/node-25.tar.gz'};
  app.extraInfo = extraInfo;
  return app;
}

AppVersionLookup _lookup(_FakeCatalog catalog, _FakeMetadata metadata) =>
    AppVersionLookup(catalog: catalog, metadata: metadata, now: () => _today);

void main() {
  group('AppVersionLookup effect order', () {
    test('schedule labels win and the release index is not fetched', () async {
      final catalog = _FakeCatalog(_nodeApp());
      final metadata = _FakeMetadata(
        schedule: {
          'v24': {
            'lts': '2025-10-28',
            'end': '2028-04-30',
            'codename': 'Krypton',
          },
          'v22': {'lts': '2024-10-29', 'end': '2027-04-30', 'codename': 'Jod'},
        },
        releaseLabels: {'25.9.0': 'Current'},
      );

      final info = await _lookup(catalog, metadata).lookup('nodejs');

      expect(info.ltsLabels, {'24.15.0': 'Krypton', '22.22.2': 'Jod'});
      expect(metadata.scheduleCalls, 1);
      expect(metadata.releaseCalls, 0);
      expect(info.versions, ['25.9.0', '24.15.0', '22.22.2']);
      expect(info.latestVersion, '25.9.0');
      expect(info.downloadUrls, {
        '25.9.0': 'https://example.test/node-25.tar.gz',
      });
    });

    test(
      'an unusable schedule falls back to the filtered release index',
      () async {
        final catalog = _FakeCatalog(_nodeApp());
        final metadata = _FakeMetadata(
          // No `lts` window for these majors: the schedule cannot label them.
          schedule: {
            'v24': {'end': '2028-04-30'},
            'v22': {'end': '2027-04-30'},
          },
          releaseLabels: {'24.15.0': 'Krypton', '20.11.0': 'Iron'},
        );

        final info = await _lookup(catalog, metadata).lookup('nodejs');

        // The release index is narrowed to majors still inside their support
        // window; a major missing from the schedule is dropped, not guessed.
        expect(metadata.releaseCalls, 1);
        expect(metadata.releaseVersions, ['25.9.0', '24.15.0', '22.22.2']);
        expect(info.ltsLabels, {'24.15.0': 'Krypton'});
      },
    );

    test('an offline schedule still filters release-index labels', () async {
      final catalog = _FakeCatalog(_nodeApp());
      final metadata = _FakeMetadata(
        scheduleFails: true,
        releaseLabels: {'25.9.0': 'Current', '24.15.0': 'Krypton'},
      );

      final info = await _lookup(catalog, metadata).lookup('nodejs');

      // Without a schedule the newest LTS major in the index is kept.
      expect(metadata.releaseCalls, 1);
      expect(info.ltsLabels, {'25.9.0': 'Current'});
    });

    test('online with no schedule keeps only the newest index major', () async {
      final catalog = _FakeCatalog(_nodeApp());
      final metadata = _FakeMetadata(
        schedule: null,
        releaseLabels: {'24.15.0': 'Krypton', '22.22.2': 'Jod'},
      );

      final info = await _lookup(catalog, metadata).lookup('nodejs');

      expect(info.ltsLabels, {'24.15.0': 'Krypton'});
    });

    test('catalog lts_labels and lts are the final offline fallback', () async {
      final catalog = _FakeCatalog(
        _nodeApp(
          extraInfo: {
            'lts_labels': {'24.15.0': 'Krypton '},
            'lts': ['22.22.2'],
          },
        ),
      );
      final metadata = _FakeMetadata(
        scheduleFails: true,
        releaseFails: true,
        releaseLabels: {'24.15.0': 'Krypton'},
      );

      final info = await _lookup(catalog, metadata).lookup('nodejs');

      expect(info.ltsLabels, {'24.15.0': 'Krypton', '22.22.2': 'LTS'});
    });

    test('a non-Node app never touches Node metadata', () async {
      final catalog = _FakeCatalog(
        AppModel(
            appId: 'php84',
            name: 'PHP 8.4',
            categories: const ['runtime'],
            versions: const ['8.4.27'],
          )
          ..extraInfo = {
            'lts': ['8.4.27'],
          },
      );
      final metadata = _FakeMetadata();

      final info = await _lookup(catalog, metadata).lookup('php84');

      expect(metadata.scheduleCalls, 0);
      expect(metadata.releaseCalls, 0);
      expect(info.ltsLabels, {'8.4.27': 'LTS'});
      expect(info.name, 'PHP 8.4');
      expect(info.latestVersion, '8.4.27');
    });

    test('a missing catalog entry fails the lookup', () async {
      final catalog = _FakeCatalog(null);
      final metadata = _FakeMetadata();

      await expectLater(
        _lookup(catalog, metadata).lookup('ghost'),
        throwsA(isA<Exception>()),
      );
      expect(catalog.requestedIds, ['ghost']);
    });
  });

  group('AppVersionLookup.catalogLtsLabels', () {
    test('parses label maps and bare version lists', () {
      expect(
        AppVersionLookup.catalogLtsLabels({
          'lts_labels': {'1.2.3': ' Foo '},
          'lts': ['4.5.6'],
        }),
        {'1.2.3': 'Foo', '4.5.6': 'LTS'},
      );
    });

    test('keeps the label map when both keys describe one version', () {
      expect(
        AppVersionLookup.catalogLtsLabels({
          'lts_labels': {'1.2.3': 'Foo'},
          'lts': ['1.2.3'],
        }),
        {'1.2.3': 'Foo'},
      );
    });

    test('ignores empty labels and unrelated keys', () {
      expect(
        AppVersionLookup.catalogLtsLabels({
          'lts_labels': {'1.2.3': '  ', '2.0.0': null},
          'lts': <String>[],
          'other': 'x',
        }),
        isEmpty,
      );
    });
  });
}
