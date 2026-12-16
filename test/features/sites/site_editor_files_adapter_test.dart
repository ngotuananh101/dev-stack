import 'dart:io';

import 'package:dev_stack/core/config/app_config.dart';
import 'package:dev_stack/core/services/ssl_service.dart';
import 'package:dev_stack/core/services/ssl_preference.dart';
import 'package:dev_stack/features/sites/data/site_editor_files_adapter.dart';
import 'package:dev_stack/features/sites/data/site_paths.dart';
import 'package:dev_stack/features/sites/domain/site_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// The certificate preference seam: the adapter only resolves paths here, so
/// no privileged action or certificate generation runs.
final class _FixedPreference implements SslCertificatePreference {
  @override
  bool? read() => false;

  @override
  void Function() listen(void Function(bool? installed) listener) => () {};

  @override
  Future<void> write(bool installed) async {}
}

SiteModel _site(String domain) => SiteModel(
  domain: domain,
  rootDir: '/srv/$domain',
  siteType: 'static',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;
  late String previousBase;
  late SslService ssl;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('sites_editor_files_test_');
    previousBase = AppConfig.baseDir;
    AppConfig.initialize(baseDir: temp.path);
    ssl = SslService(_FixedPreference());
  });

  tearDown(() {
    AppConfig.initialize(baseDir: previousBase);
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  SiteEditorFilesAdapter adapter() => SiteEditorFilesAdapter(ssl: () => ssl);

  group('config paths', () {
    test('pins the managed vhost path per type and domain', () {
      final files = adapter();
      for (final type in siteEditableWebserverTypes) {
        expect(
          files.configPath(type, 'example.test'),
          p.join(AppConfig.vhostsDir, type, 'example.test.conf'),
        );
      }
    });

    test('rejects unknown types and traversal domains before disk access', () {
      final files = adapter();
      expect(() => files.configPath('iis', 'example.test'), throwsArgumentError);
      expect(
        () => files.configPath('nginx', '../escape'),
        throwsArgumentError,
      );

      // Same guard when a read derives the path from a stored record: no file
      // is created for the traversal-shaped domain.
      expect(
        () => files.readConfig(_site('../escape'), 'nginx'),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => files.getConfigs(_site('../escape')),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  group('config reads and writes', () {
    test('getConfigs reports an empty string for a missing file', () async {
      final files = adapter();
      final configs = await files.getConfigs(_site('missing.test'));
      expect(configs.keys, siteEditableWebserverTypes);
      expect(configs.values, everyElement(isEmpty));
      // A read does not create anything; only readConfig does, like the
      // editor's createIfMissing.
      expect(
        Directory(p.join(AppConfig.vhostsDir, 'nginx')).existsSync(),
        isFalse,
      );
    });

    test('readConfig creates a missing file empty, like the editor', () async {
      final files = adapter();
      final result = await files.readConfig(_site('new.test'), 'nginx');

      expect(result.text, isEmpty);
      expect(result.byteSize, 0);
      final created = File(
        p.join(AppConfig.vhostsDir, 'nginx', 'new.test.conf'),
      );
      expect(created.existsSync(), isTrue);
      expect(created.readAsBytesSync(), isEmpty);
    });

    test('readConfig returns the original byte size, not the text length', () async {
      final files = adapter();
      final file = File(p.join(AppConfig.vhostsDir, 'apache', 'bytes.test.conf'))
        ..createSync(recursive: true)
        ..writeAsStringSync('héllo'); // 6 UTF-8 bytes, 5 chars.

      final result = await files.readConfig(_site('bytes.test'), 'apache');
      expect(result.text, 'héllo');
      expect(result.byteSize, file.lengthSync());
      expect(result.byteSize, isNot(result.text.length));
    });

    test('readConfig decodes like the editor: lossy fallback for bad bytes', () async {
      File(p.join(AppConfig.vhostsDir, 'caddy', 'bad.test.conf'))
        ..createSync(recursive: true)
        ..writeAsBytesSync([0xC3, 0x28]);

      final result = await adapter().readConfig(_site('bad.test'), 'caddy');
      expect(result.text, String.fromCharCodes([0xC3, 0x28]));
      expect(result.byteSize, 2);
    });

    test('readConfig tolerates malformed bytes in a large file', () async {
      final bytes = List<int>.filled(1024 * 1024 + 1, 0xFF);
      final file = File(p.join(AppConfig.vhostsDir, 'nginx', 'huge.test.conf'))
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes);

      final result = await adapter().readConfig(_site('huge.test'), 'nginx');
      expect(result.byteSize, bytes.length);
      expect(result.text, contains('�'));
      expect(file.lengthSync(), bytes.length);
    });

    test('readConfig keeps strict-then-fallback for small files', () async {
      // Small files decode inline: strict UTF-8 first, so valid text keeps its
      // exact characters, and mixed encodings fall back to char codes.
      File(p.join(AppConfig.vhostsDir, 'nginx', 'small.test.conf'))
        ..createSync(recursive: true)
        ..writeAsStringSync('127.0.0.1 café.test\n');

      final read = await adapter().readConfig(_site('small.test'), 'nginx');
      expect(read.text, '127.0.0.1 café.test\n');
      expect(
        await SiteEditorFilesAdapter.decodeConfigBytes([0xC3, 0x28]),
        String.fromCharCodes([0xC3, 0x28]),
      );
    });

    test('large config decoding is offloaded with Isolate.run', () async {
      // A large malformed-tolerant UTF-8 decode must not run on the UI isolate;
      // the output alone cannot show which isolate did the work, so pin the
      // implementation the way the background-process policy test pins its
      // source expectations.
      final source = await File(
        'lib/features/sites/data/site_editor_files_adapter.dart',
      ).readAsString();

      expect(source, contains('import \'dart:isolate\';'));
      expect(source, contains('Isolate.run('));
      expect(
        source,
        contains('utf8.decode(snapshot, allowMalformed: true)'),
      );
    });

    test('writeConfig writes the vhost and leaves restarts to the caller', () async {
      final files = adapter();
      // The editor reaches Save only after its load created the file/dir.
      Directory(p.join(AppConfig.vhostsDir, 'nginx')).createSync(recursive: true);
      await files.writeConfig(_site('write.test'), 'nginx', 'server {}\n');

      expect(
        File(
          p.join(AppConfig.vhostsDir, 'nginx', 'write.test.conf'),
        ).readAsStringSync(),
        'server {}\n',
      );
    });
  });

  group('certificate files', () {
    test('getSslFiles reports empty strings for missing files', () async {
      final files = await adapter().getSslFiles(_site('certs.test'));
      expect(files, {'cert': '', 'key': ''});
    });

    test('getSslFiles and writeSslFile use the SSL service paths', () async {
      final files = adapter();
      final certFile = File(ssl.getSiteCertPath('certs.test'))
        ..createSync(recursive: true)
        ..writeAsStringSync('CERT');
      File(ssl.getSiteKeyPath('certs.test')).writeAsStringSync('KEY');

      expect(await files.getSslFiles(_site('certs.test')), {
        'cert': 'CERT',
        'key': 'KEY',
      });

      await files.writeSslFile(_site('certs.test'), 'cert', 'CERT2');
      await files.writeSslFile(_site('certs.test'), 'key', 'KEY2');
      expect(certFile.readAsStringSync(), 'CERT2');
      expect(
        File(ssl.getSiteKeyPath('certs.test')).readAsStringSync(),
        'KEY2',
      );
    });

    test('validates the domain before touching a certificate path', () {
      final files = SiteEditorFilesAdapter(
        ssl: () => throw StateError('SSL service must not be reached'),
      );
      // The domain guard runs first, so the lazy service is never obtained.
      expect(
        () => files.getSslFiles(_site('../escape')),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => files.writeSslFile(_site('../escape'), 'cert', 'x'),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  group('log reads', () {
    File logFile(String domain, String name) =>
        File(p.join(siteLogsDirFor(domain), name));

    test('distinguishes a missing log from an empty one', () async {
      final files = adapter();
      expect(
        await files.getLogContent(_site('logs.test'), 'nginx_access'),
        'Log file not found',
      );

      logFile('logs.test', 'nginx_access.log')
        ..createSync(recursive: true)
        ..writeAsStringSync('');
      expect(
        await files.getLogContent(_site('logs.test'), 'nginx_access'),
        'Log file is empty',
      );
    });

    test('returns the requested tail and keeps the default budget', () async {
      final files = adapter();
      logFile('logs.test', 'apache_access.log')
        ..createSync(recursive: true)
        ..writeAsStringSync('one\ntwo\nthree\nfour\nfive\n');

      expect(
        await files.getLogContent(_site('logs.test'), 'apache_access', lines: 2),
        'four\nfive',
      );
      expect(
        await files.getLogContent(_site('logs.test'), 'apache_access'),
        'one\ntwo\nthree\nfour\nfive',
      );
    });

    test('the byte budget keeps an in-cap sentinel and drops one beyond it', () async {
      // Near-boundary fixture: DROP sits just past the 1 MiB tail budget and
      // KEEP sits well inside it. The line limit (4000) covers every line, so
      // only the byte budget can drop DROP. A reader that decodes the whole
      // file then slices lines would return both sentinels.
      const budget = 1024 * 1024;
      final newer = List<String>.filled(1000, 'n' * 1048).join('\n');
      final file = logFile('logs.test', 'nginx_access.log')
        ..createSync(recursive: true)
        ..writeAsStringSync('old\nDROP\n$newer\nKEEP\ntail\n');
      // Only ~443 bytes over budget, so this is a real boundary fixture.
      expect(file.lengthSync(), greaterThan(budget));
      expect(file.lengthSync(), lessThan(budget + 1024));

      final content = await adapter().getLogContent(
        _site('logs.test'),
        'nginx_access',
        lines: 4000,
      );

      expect(content, contains('KEEP'));
      expect(content, isNot(contains('DROP')));
      expect(content, endsWith('KEEP\ntail'));
    });

    test('unknown log ids fall back to the nginx access log', () async {
      logFile('logs.test', 'nginx_access.log')
        ..createSync(recursive: true)
        ..writeAsStringSync('fallback\n');
      expect(
        await adapter().getLogContent(_site('logs.test'), 'unknown'),
        'fallback',
      );
    });

    test('validates the domain before reading a log', () async {
      final files = SiteEditorFilesAdapter(
        ssl: () => throw StateError('SSL service must not be reached'),
      );
      expect(
        () => files.getLogContent(_site('../escape'), 'nginx_access'),
        throwsA(isA<ArgumentError>()),
      );
    });
  });
}
