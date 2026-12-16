import 'dart:async';
import 'dart:io';

import 'package:dev_stack/features/hosts/application/hosts_controller.dart';
import 'package:dev_stack/features/hosts/application/hosts_managed_block.dart';
import 'package:dev_stack/features/hosts/domain/hosts_document.dart';
import 'package:dev_stack/features/hosts/domain/hosts_document_port.dart';
import 'package:flutter_test/flutter_test.dart';

/// A scripted document boundary. [reads] hands out one completer per call so a
/// test can finish them out of order; [writes] records each write.
class _FakeDocumentPort implements HostsDocumentPort {
  _FakeDocumentPort({this.path = '/etc/hosts', this.writeResult = true});

  @override
  final String path;

  final bool writeResult;
  final List<String> writes = [];
  final List<Completer<HostsDocument>> reads = [];
  var readCalls = 0;

  @override
  Future<HostsDocument> read() {
    readCalls++;
    final completer = Completer<HostsDocument>();
    reads.add(completer);
    return completer.future;
  }

  @override
  Future<bool> write(String content) async {
    writes.add(content);
    return writeResult;
  }
}

void main() {
  group('HostsController', () {
    test('exposes the adapter path', () {
      final controller = HostsController(
        _FakeDocumentPort(path: r'C:\Windows\System32\drivers\etc\hosts'),
      );

      expect(controller.path, r'C:\Windows\System32\drivers\etc\hosts');
    });

    test('load returns the text and the actual byte size', () async {
      final port = _FakeDocumentPort();
      final controller = HostsController(port);

      final loading = controller.load();
      port.reads.single.complete(
        const HostsDocument(text: '127.0.0.1 café.test', byteSize: 24),
      );

      final result = await loading;
      expect(result, isA<HostsLoaded>());
      final document = (result as HostsLoaded).document;
      expect(document.text, '127.0.0.1 café.test');
      expect(document.byteSize, 24);
    });

    test('load surfaces an actionable read failure as its message', () async {
      final port = _FakeDocumentPort();
      final controller = HostsController(port);

      final loading = controller.load();
      port.reads.single.completeError(
        const HostsReadException('File does not exist: /etc/hosts'),
      );

      final result = await loading;
      expect(result, isA<HostsLoadFailed>());
      expect(
        (result as HostsLoadFailed).message,
        'File does not exist: /etc/hosts',
      );
    });

    test('load lets an unexpected failure propagate', () async {
      final port = _FakeDocumentPort();
      final controller = HostsController(port);

      final loading = controller.load();
      port.reads.single.completeError(const FileSystemException('boom'));

      await expectLater(loading, throwsA(isA<FileSystemException>()));
    });

    test('save delegates the text and returns the write result', () async {
      final port = _FakeDocumentPort(writeResult: false);
      final controller = HostsController(port);

      final result = await controller.save('127.0.0.1 app.test');

      expect(result, isFalse);
      expect(port.writes, ['127.0.0.1 app.test']);
    });
  });

  group('HostsManagedBlock', () {
    test(
      'writes the formatted document and returns the write result',
      () async {
        final written = <String>[];
        final block = HostsManagedBlock(
          read: () async => '127.0.0.1 localhost\n',
          write: (content) async {
            written.add(content);
            return true;
          },
        );

        final ok = await block.update(['127.0.0.1 a.test', '127.0.0.1 b.test']);

        expect(ok, isTrue);
        expect(
          written.single,
          '127.0.0.1 localhost\n\n'
          '# [PONTA-START]\n'
          '127.0.0.1 a.test\n'
          '127.0.0.1 b.test\n'
          '# [PONTA-END]\n',
        );
      },
    );

    test('preserves unrelated content around an existing block', () async {
      final written = <String>[];
      final block = HostsManagedBlock(
        read: () async =>
            '# header\n127.0.0.1 localhost\n'
            '# [PONTA-START]\n127.0.0.1 old.test\n# [PONTA-END]\n# tail\n',
        write: (content) async {
          written.add(content);
          return true;
        },
      );

      await block.update(['127.0.0.1 new.test']);

      expect(written.single, contains('# header'));
      expect(written.single, contains('# tail'));
      expect(written.single, isNot(contains('old.test')));
      expect(written.single, contains('127.0.0.1 new.test'));
    });

    test('returns false when the delegated write is denied', () async {
      final block = HostsManagedBlock(
        read: () async => '',
        write: (_) async => false,
      );

      expect(await block.update(['127.0.0.1 a.test']), isFalse);
    });
  });
}
