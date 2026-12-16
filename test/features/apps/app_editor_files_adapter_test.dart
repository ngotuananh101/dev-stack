import 'dart:convert';
import 'dart:io';

import 'package:dev_stack/features/apps/data/app_editor_files_adapter.dart';
import 'package:dev_stack/features/apps/domain/app_editor_files.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const adapter = AppEditorFilesAdapter();
  late Directory root;

  setUp(() => root = Directory.systemTemp.createTempSync('app_editor_'));
  tearDown(() => root.deleteSync(recursive: true));

  group('configPath', () {
    test('resolves the php.ini of a PHP app', () {
      final app = AppModel(
        appId: 'php82',
        name: 'PHP 8.2',
        categories: const ['language'],
        groupName: 'php',
        location: root.path,
      );

      expect(adapter.configPath(app), endsWith('php.ini'));
    });

    test('resolves the bundled webserver config and null without location', () {
      final nginx = AppModel(
        appId: 'nginx',
        name: 'Nginx',
        categories: const ['webserver'],
        groupName: 'webserver',
        location: root.path,
      );

      expect(adapter.configPath(nginx), isNotNull);
      expect(
        adapter.configPath(
          AppModel(appId: 'nginx', name: 'Nginx', categories: const []),
        ),
        isNull,
      );
    });

    test('resolves the isolated my.ini of a MySQL app', () {
      final mysql = AppModel(
        appId: 'mysql',
        name: 'MySQL',
        categories: const ['database'],
        groupName: 'mysql',
        location: root.path,
        installedVersion: '8.0.36',
      );

      expect(adapter.configPath(mysql), endsWith('mysql-8.0.36/my.ini'));
    });
  });

  group('read', () {
    test('returns decoded text and the real byte size', () async {
      final file = File('${root.path}/nginx.conf')
        ..writeAsStringSync('worker_processes 1;');

      final result = await adapter.read(file.path);

      expect(result.text, 'worker_processes 1;');
      expect(result.byteSize, 19);
    });

    test('missing file throws the typed missing exception', () async {
      await expectLater(
        () => adapter.read('${root.path}/absent.conf'),
        throwsA(
          isA<AppConfigFileMissingException>().having(
            (e) => e.path,
            'path',
            '${root.path}/absent.conf',
          ),
        ),
      );
    });

    test('non-UTF-8 bytes fall back to char codes like the editor', () async {
      final file = File('${root.path}/legacy.ini')
        ..writeAsBytesSync([0x80, 0xff, 0x41, 0x42]);

      final result = await adapter.read(file.path);

      expect(result.text, String.fromCharCodes([0x80, 0xff, 0x41, 0x42]));
      expect(result.byteSize, 4);
    });
  });

  group('decodeConfigBytes', () {
    test('large input decodes tolerantly off the char-code fallback', () async {
      final bytes = List<int>.filled(1024 * 1024 + 1, 0x41);
      final text = await AppEditorFilesAdapter.decodeConfigBytes(bytes);
      expect(utf8.encode(text).length, bytes.length);
    });
  });
}
