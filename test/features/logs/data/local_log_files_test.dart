import 'dart:io';

import 'package:dev_stack/features/logs/data/local_log_files.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;
  late String directory;
  late LocalLogFiles files;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('local_log_files_');
    directory = root.path;
    files = LocalLogFiles(logsDirectory: () => directory);
  });
  tearDown(() => root.delete(recursive: true));

  test('lists only root log files in descending path order', () async {
    final older = await File('${root.path}/2026-01-01.log').create();
    final newer = await File('${root.path}/2026-01-02.log').create();
    await File('${root.path}/notes.txt').create();
    await File('${root.path}/nested.log/child.log').create(recursive: true);

    final sources = await files.list();
    expect(sources.map((source) => source.path), [newer.path, older.path]);
    expect(sources.map((source) => source.name), [
      '2026-01-02.log',
      '2026-01-01.log',
    ]);
    directory = '${root.path}/missing';
    expect(await files.list(), isEmpty);
  });

  test('returns empty tails for missing and unavailable file data', () async {
    for (final path in ['${root.path}/missing.log', root.path]) {
      final tail = await files.readTail(path);
      expect(tail.lines, isEmpty);
      expect(tail.truncated, isFalse);
    }
  });

  test('keeps only the newest 4000 lines when over the line budget', () async {
    final file = await File(
      '${root.path}/lines.log',
    ).writeAsString(List.generate(4100, (index) => 'line $index').join('\n'));
    final tail = await files.readTail(file.path);
    expect(tail.truncated, isTrue);
    expect(tail.lines, hasLength(4000));
    expect(tail.lines.first, 'line 100');
    expect(tail.lines.last, 'line 4099');
    expect(() => tail.lines.clear(), throwsUnsupportedError);
  });

  test('drops a partial first line when over the byte budget', () async {
    final file = await File('${root.path}/bytes.log')
        .writeAsString('${'x' * (1024 * 1024)}\nnewest complete line\n');
    final tail = await files.readTail(file.path);
    expect(tail.truncated, isTrue);
    expect(tail.lines, ['newest complete line']);
  });

  test(
    'deletes only the requested file and reports when it is absent',
    () async {
      final target = await File('${root.path}/target.log').create();
      final neighbor = await File('${root.path}/neighbor.log').create();
      expect(await files.delete(target.path), isTrue);
      expect(await target.exists(), isFalse);
      expect(await neighbor.exists(), isTrue);
      expect(await files.delete(target.path), isFalse);
    },
  );
}
