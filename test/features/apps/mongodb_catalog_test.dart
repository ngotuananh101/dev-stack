import 'package:dev_stack/features/apps/data/apps_repository.dart';
import 'package:flutter_test/flutter_test.dart';

const _base = 'https://fastdl.mongodb.org/linux/mongodb-linux-x86_64';
const _legacyUrl = '$_base-{mongo_distro}-8.0.40.tgz';

const _mongo = {
  'id': 'mongodb',
  'name': 'MongoDB',
  'versions': {'8.0.40': _legacyUrl},
};

void main() {
  test('uses the exact MongoDB archive for the host distro', () {
    final app = AppsRepository.mergeAppsCatalog(
      [
        {
          ..._mongo,
          'versions_by_distro': {
            'ubuntu2004': {'8.0.40': '$_base-ubuntu2004-8.0.40.tgz'},
            'ubuntu2404': {'9.0.9': '$_base-ubuntu2404-9.0.9.tgz'},
          },
        },
      ],
      {},
      mongoDistro: 'ubuntu2404',
    ).single;

    expect(app.versions, ['9.0.9']);
    expect(app.versionLinks, {'9.0.9': '$_base-ubuntu2404-9.0.9.tgz'});
  });

  test('does not offer MongoDB versions absent for the host distro', () {
    final app = AppsRepository.mergeAppsCatalog(
      [
        {
          ..._mongo,
          'versions_by_distro': {
            'ubuntu2404': {'9.0.9': '$_base-ubuntu2404-9.0.9.tgz'},
          },
        },
      ],
      {},
      mongoDistro: 'ubuntu2004',
    ).single;

    expect(app.versions, isEmpty);
    expect(app.versionLinks, isEmpty);
  });

  test('still reads a cached MongoDB catalog without distro metadata', () {
    final app = AppsRepository.mergeAppsCatalog(
      [_mongo],
      {},
      mongoDistro: 'debian12',
    ).single;

    expect(app.versions, ['8.0.40']);
    expect(app.versionLinks, {'8.0.40': _legacyUrl});
  });
}
