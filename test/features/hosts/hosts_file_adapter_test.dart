import 'dart:convert';
import 'dart:io';

import 'package:dev_stack/features/hosts/data/hosts_file_adapter.dart';
import 'package:dev_stack/features/hosts/domain/hosts_document.dart';
import 'package:dev_stack/features/hosts/domain/hosts_managed_block_policy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory temp;

  setUp(
    () => temp = Directory.systemTemp.createTempSync('hosts_adapter_test_'),
  );
  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  HostsFileAdapter adapterFor(File file) =>
      HostsFileAdapter(hostsPathOverride: file.path, isLinuxOverride: true);

  group('HostsFileAdapter path resolution', () {
    test('resolveHostsPath returns the platform hosts path', () {
      expect(HostsFileAdapter.resolveHostsPath(isLinux: true), '/etc/hosts');
      expect(
        HostsFileAdapter.resolveHostsPath(isLinux: false),
        r'C:\Windows\System32\drivers\etc\hosts',
      );
    });

    test('hostsPath matches the current OS', () {
      final expected = Platform.isLinux
          ? '/etc/hosts'
          : r'C:\Windows\System32\drivers\etc\hosts';
      expect(HostsFileAdapter.hostsPath, expected);
    });
  });

  group('HostsFileAdapter.read', () {
    test('reports the text and the real byte size', () async {
      final file = File(p.join(temp.path, 'hosts'));
      // 'é' is two UTF-8 bytes, so the byte size differs from the rune count.
      file.writeAsBytesSync(utf8.encode('127.0.0.1 localhost\n# café\n'));

      final document = await adapterFor(file).read();

      expect(document.text, '127.0.0.1 localhost\n# café\n');
      expect(document.byteSize, file.lengthSync());
    });

    test('exposes the configured path', () {
      final file = File(p.join(temp.path, 'hosts'));
      expect(adapterFor(file).path, file.path);
    });

    test('throws an actionable error when the file is missing', () async {
      final file = File(p.join(temp.path, 'missing-hosts'));

      await expectLater(
        adapterFor(file).read(),
        throwsA(
          isA<HostsReadException>().having(
            (error) => error.message,
            'message',
            contains('File does not exist: ${file.path}'),
          ),
        ),
      );
    });
  });

  group('HostsFileAdapter.readLenient', () {
    test('returns the file text when it exists', () async {
      final file = File(p.join(temp.path, 'hosts'))
        ..writeAsStringSync('127.0.0.1 localhost\n');

      expect(await adapterFor(file).readLenient(), '127.0.0.1 localhost\n');
    });

    test('returns an empty document when the file is missing', () async {
      final file = File(p.join(temp.path, 'missing-hosts'));

      expect(await adapterFor(file).readLenient(), isEmpty);
    });
  });

  group('HostsFileAdapter.writeHosts', () {
    test('writes the temporary target directly when permitted', () async {
      final file = File(p.join(temp.path, 'hosts'));
      final adapter = adapterFor(file);

      final ok = await adapter.writeHosts('127.0.0.1 app.test\n');

      expect(ok, isTrue);
      expect(file.readAsStringSync(), '127.0.0.1 app.test\n');
    });

    test(
      'returns false when the direct and elevated writes are denied',
      () async {
        // A directory that does not exist cannot be written directly, and the
        // fake runner denies the elevated copy, so the write path returns false
        // without ever touching a real hosts target.
        final file = File(p.join(temp.path, 'missing-dir', 'hosts'));
        final adapter = HostsFileAdapter(
          hostsPathOverride: file.path,
          isLinuxOverride: true,
        );

        final ok = await adapter.writeHosts(
          '127.0.0.1 app.test\n',
          skipDirectWrite: true,
          runProcess: (exec, args) async => ProcessResult(1, 1, '', 'denied'),
        );

        expect(ok, isFalse);
      },
    );
  });

  group('HostsFileAdapter.writeHosts elevated path', () {
    test('pins Linux argv order before the elevated copy', () async {
      final target = File(p.join(temp.path, 'missing-dir', 'hosts'));
      final adapter = HostsFileAdapter(
        hostsPathOverride: target.path,
        isLinuxOverride: true,
      );
      final commands = <({String exec, List<String> args})>[];

      final ok = await adapter.writeHosts(
        '127.0.0.1 app.test\n',
        skipDirectWrite: true,
        runProcess: (exec, args) async {
          commands.add((exec: exec, args: args));
          return ProcessResult(1, 0, '', '');
        },
      );

      expect(ok, isTrue);
      expect(commands, hasLength(2));
      // chmod 600 <tempFile> runs first, then pkexec cp <tempFile> <target>.
      expect(commands[0].exec, 'chmod');
      expect(commands[0].args[0], '600');
      final tempFile = commands[0].args[1];
      expect(File(tempFile).parent.path, contains('ponta_hosts_'));
      expect(commands[1].exec, 'pkexec');
      expect(commands[1].args, ['cp', tempFile, target.path]);
    });

    test('deletes the temporary directory after success and failure', () async {
      final file = File(p.join(temp.path, 'missing-dir', 'hosts'));
      final adapter = HostsFileAdapter(
        hostsPathOverride: file.path,
        isLinuxOverride: true,
      );

      for (final exitCode in [0, 1]) {
        String? tempDirPath;
        final ok = await adapter.writeHosts(
          '127.0.0.1 app.test\n',
          skipDirectWrite: true,
          runProcess: (exec, args) async {
            if (exec == 'chmod') {
              tempDirPath = File(args[1]).parent.path;
            }
            return ProcessResult(1, exitCode, '', '');
          },
        );

        expect(ok, exitCode == 0);
        expect(tempDirPath, isNotNull);
        expect(Directory(tempDirPath!).existsSync(), isFalse);
      }
    });
  });

  group('managed block policy', () {
    test('appends an absent block and preserves unrelated lines', () {
      expect(
        HostsManagedBlockPolicy.replace(
          '127.0.0.1 localhost',
          domainLines: ['127.0.0.1 a.test'],
        ),
        '127.0.0.1 localhost\n\n'
        '# [PONTA-START]\n127.0.0.1 a.test\n# [PONTA-END]\n',
      );
    });

    test('replaces an existing block in document order', () {
      const hosts =
          '# header\n127.0.0.1 localhost\n'
          '# [PONTA-START]\n127.0.0.1 old.test\n# [PONTA-END]\n# tail\n';
      final out = HostsManagedBlockPolicy.replace(
        hosts,
        domainLines: ['127.0.0.1 new.test'],
      );

      expect(out, contains('# header'));
      expect(out, contains('# tail'));
      expect(out, isNot(contains('old.test')));
      expect(out, contains('127.0.0.1 new.test'));
    });

    test('no RangeError when end precedes start', () {
      const hosts = '# [PONTA-END]\n# [PONTA-START]\n127.0.0.1 orphan\n';
      final out = HostsManagedBlockPolicy.replace(
        hosts,
        domainLines: ['127.0.0.1 fixed.test'],
      );

      expect(out, contains('# [PONTA-START]'));
      expect(out, contains('127.0.0.1 fixed.test'));
      expect(out, contains('# [PONTA-END]'));
      expect(out.split('# [PONTA-START]'), hasLength(3));
      expect(out.split('# [PONTA-END]'), hasLength(3));
    });

    test('replaces only the first block for duplicated markers', () {
      const hosts =
          '# [PONTA-START]\n127.0.0.1 a.test\n# [PONTA-END]\n'
          '# [PONTA-START]\n127.0.0.1 b.test\n# [PONTA-END]\n';
      final out = HostsManagedBlockPolicy.replace(
        hosts,
        domainLines: ['127.0.0.1 replaced.test'],
      );

      expect(out, isNot(contains('127.0.0.1 a.test')));
      expect(out, contains('127.0.0.1 b.test'));
      expect(out, contains('127.0.0.1 replaced.test'));
      expect(out.split('# [PONTA-START]'), hasLength(3));
      expect(out.split('# [PONTA-END]'), hasLength(3));
    });
  });
}
