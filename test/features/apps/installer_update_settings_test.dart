import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:dev_stack/core/config/app_config.dart';
import 'package:dev_stack/core/services/log_service.dart';
import 'package:dev_stack/core/services/ssl_service.dart';
import 'package:dev_stack/features/apps/data/app_installer_service.dart';
import 'package:dev_stack/features/apps/data/php_settings_provider.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../helpers/php_bundle_fixture.dart';
import '../../helpers/runtime_bundle_fixture.dart';

class _Downloads implements HttpClientAdapter {
  _Downloads(this.archive);
  final Archive archive;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.uri.host != 'example.test') {
      // Composer is optional; never download it or change the user's PATH.
      return ResponseBody.fromString('', 404);
    }
    return ResponseBody.fromBytes(ZipEncoder().encode(archive), 200);
  }

  @override
  void close({bool force = false}) {}
}

class _QuietLog extends Fake implements LogService {
  @override
  Future<void> info(String message) async {}
  @override
  Future<void> error(String message) async {}
}

class _NoSsl extends Fake implements SslService {
  @override
  bool get isInstalled => false;
  @override
  String getSiteCertPath(String domain) => '';
  @override
  String getSiteKeyPath(String domain) => '';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late Directory payload;
  late AppModel app;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('update settings ');
    AppConfig.initialize(baseDir: temp.path);
    payload = Directory(p.join(temp.path, 'payload'))..createSync();
  });
  tearDown(() {
    AppConfig.initialize(baseDir: AppConfig.defaultBaseDir);
    temp.deleteSync(recursive: true);
  });

  Directory previous(String id, {String? group}) {
    final old = Directory(p.join(AppConfig.appsDir, id, '8.4.26'))
      ..createSync(recursive: true);
    app = AppModel(
      appId: id,
      name: id,
      categories: [],
      groupName: group,
      location: old.path,
      installedVersion: '8.4.26',
      isInstalled: true,
    )..versionLinks = {'8.4.27': 'https://example.test/app.zip'};
    return old;
  }

  File write(Directory dir, String name, String value) {
    final file = File(p.join(dir.path, name));
    file.parent.createSync(recursive: true);
    return file..writeAsStringSync(value);
  }

  Future<String> install() async {
    final archive = Archive();
    for (final file in payload.listSync(recursive: true).whereType<File>()) {
      final name = p
          .relative(file.path, from: payload.path)
          .replaceAll('\\', '/');
      archive.addFile(ArchiveFile.bytes('app/$name', file.readAsBytesSync()));
    }
    final dio = Dio()..httpClientAdapter = _Downloads(archive);
    return AppInstallerService(
      _QuietLog(),
      dio: dio,
      readSslService: _NoSsl.new,
    ).install(app, '8.4.27');
  }

  test('flat PHP keeps edited ini and points enabled DLLs at the new install', () async {
    final old = previous('php84', group: 'php');
    final ini = write(
      old,
      'php.ini',
      'memory_limit=768M\r\n'
          'extension="${p.join(old.path, 'ext', 'php_intl.dll')}"\r\n'
          ';extension=curl\r\n',
    );
    write(payload, 'php.ini', 'memory_limit=2G\nextension=curl\n');
    write(payload, 'ext/php_intl.dll', 'new binary');
    write(payload, 'ext/php_curl.dll', 'new binary');
    final path = await install();
    expect(
      File(p.join(path, 'php.ini')).readAsStringSync(),
      'memory_limit=768M\r\nextension="${p.join(path, 'ext', 'php_intl.dll')}"\r\n;extension=curl\r\n',
    );
    expect(ini.readAsStringSync(), contains(old.path));
    app.location = path;
    final extensions = await PhpSettings().getExtensions(app);
    expect(extensions.where((e) => e.isEnabled).map((e) => e.name), ['intl']);
  });

  test(
    'flat PHP skips removed bundled modules but preserves external paths',
    () async {
      final old = previous('php84', group: 'php');
      final external = '${old.path}0/ext/third-party.dll';
      write(old, 'ext/php_removed.dll', 'old binary');
      write(old, 'php.ini', 'extension=removed\nzend_extension="$external"\n');
      write(payload, 'php.ini-development', 'memory_limit=128M\n');
      final path = await install();
      final ini = File(p.join(path, 'php.ini')).readAsStringSync();
      expect(
        ini,
        isNot(matches(RegExp(r'^extension=removed', multiLine: true))),
      );
      expect(ini, contains('zend_extension="$external"'));
      expect(File(p.join(path, 'ext/php_removed.dll')).existsSync(), isFalse);
    },
  );

  Directory prepareBundles() {
    final old = previous('php84', group: 'php');
    final bundle = createPhpBundleFixture(temp);
    editBundleManifest(bundle, (m) => m['php']['version'] = '8.4.26');
    old.deleteSync();
    bundle.renameSync(old.path);
    payload = createPhpBundleFixture(temp);
    for (final sapi in ['cli', 'fpm']) {
      write(payload, 'etc/$sapi/conf.d/.keep', '');
    }
    return old;
  }

  test(
    'portable PHP keeps common settings and enabled CLI and FPM modules',
    () async {
      final old = prepareBundles();
      write(old, 'etc/php.ini', 'memory_limit=384M\n');
      for (final sapi in ['cli', 'fpm']) {
        write(old, 'etc/$sapi/conf.d/50-redis.ini', 'extension=redis.so\n');
      }
      final path = await install();
      app.location = path;
      final settings = PhpSettings();
      expect((await settings.getExtensions(app)).single.isEnabled, isTrue);
      expect(await settings.readPhpIni(app), contains('memory_limit=384M'));
      expect(
        File(p.join(path, 'etc/cli/conf.d/50-redis.ini')).readAsStringSync(),
        contains('extension=redis.so'),
      );
      await settings.toggleExtension(
        app,
        (await settings.getExtensions(app)).single,
        false,
      );
      expect((await settings.getExtensions(app)).single.isEnabled, isFalse);
    },
    skip: !Platform.isLinux,
  );

  test('portable PHP respects disabled FPM module even when enabled by new default', () async {
    final old = prepareBundles();
    write(old, 'etc/cli/conf.d/50-redis.ini', 'extension=redis.so\n');
    for (final sapi in ['cli', 'fpm']) {
      write(payload, 'etc/$sapi/conf.d/50-redis.ini', 'extension=redis.so\n');
    }
    final path = await install();
    app.location = path;
    expect((await PhpSettings().getExtensions(app)).single.isEnabled, isFalse);
    expect(
      File(p.join(path, 'etc/cli/conf.d/50-redis.ini')).readAsStringSync(),
      contains('extension=redis.so'),
    );
  }, skip: !Platform.isLinux);

  for (final entry in {
    'meilisearch': 'config.toml',
    'elasticsearch': 'config/elasticsearch.yml',
    'phpMyAdmin': 'config.inc.php',
    'nginx': 'conf/nginx.conf',
    'caddy': 'Caddyfile',
    'mongodb': 'bin/mongod.cfg',
  }.entries) {
    test(
      '${entry.key} keeps editor configuration and rebases local paths',
      () async {
        final old = previous(entry.key);
        write(old, entry.value, 'custom ${old.path}/local\n');
        write(payload, entry.value, 'default');
        final path = await install();
        expect(
          File(p.join(path, entry.value)).readAsStringSync(),
          'custom $path/local\n',
        );
      },
    );
  }

  test('removed PHP modules do not leave broken load directives', () async {
    final old = prepareBundles();
    write(old, 'etc/php.ini', 'extension=redis.so\nmemory_limit=512M\n');
    editBundleManifest(payload, (manifest) => manifest['shared_modules'] = []);
    final path = await install();
    final ini = File(p.join(path, 'etc/php.ini')).readAsStringSync();
    expect(ini, contains('memory_limit=512M'));
    expect(ini, isNot(contains('extension=redis.so')));
  }, skip: !Platform.isLinux);

  test(
    'new modules keep their defaults and user scan settings survive',
    () async {
      final old = prepareBundles();
      editBundleManifest(old, (manifest) => manifest['shared_modules'] = []);
      write(old, 'etc/fpm/conf.d/local.ini', 'display_errors=Off\n');
      write(payload, 'etc/fpm/conf.d/50-redis.ini', 'extension=redis.so\n');
      final path = await install();
      app.location = path;
      expect((await PhpSettings().getExtensions(app)).single.isEnabled, isTrue);
      expect(
        File(p.join(path, 'etc/fpm/conf.d/local.ini')).readAsStringSync(),
        'display_errors=Off\n',
      );
    },
    skip: !Platform.isLinux,
  );

  test(
    'Apache retains edits to its isolated config with a new ServerRoot',
    () async {
      final old = previous('apache');
      final config = write(
        temp,
        'vhosts/apache/_httpd.conf',
        'Define SRVROOT "${old.path}"\nTimeout 42\n',
      );
      payload = createApacheBundleFixture(temp);
      final path = await install();
      expect(config.readAsStringSync(), 'Define SRVROOT "$path"\nTimeout 42\n');
    },
    skip: !Platform.isLinux,
  );

  test(
    'legacy Redis settings survive creation of the isolated config',
    () async {
      final old = previous('redis');
      write(old, 'redis.conf', 'port 6388\n');
      write(payload, 'redis.conf', 'port 6379\n');
      await install();
      expect(
        File(p.join(AppConfig.dataDir, 'redis/redis.conf')).readAsStringSync(),
        'port 6388\n',
      );
    },
    skip: !Platform.isLinux,
  );

  test(
    'an unsafe config link fails before the old settings can be discarded',
    () async {
      final old = previous('meilisearch');
      final external = write(temp, 'outside', 'private');
      Link(p.join(old.path, 'config.toml')).createSync(external.path);
      write(payload, 'config.toml', 'default');
      await expectLater(install(), throwsA(isA<FileSystemException>()));
      expect(external.readAsStringSync(), 'private');
    },
    skip: !Platform.isLinux,
  );

  test('first install ignores a stale location', () async {
    final old = previous('meilisearch');
    app.isInstalled = false;
    write(old, 'config.toml', 'stale');
    write(payload, 'config.toml', 'new');
    final path = await install();
    expect(File(p.join(path, 'config.toml')).readAsStringSync(), 'new');
  });
}
