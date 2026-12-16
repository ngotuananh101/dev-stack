import 'dart:io';

import 'package:dev_stack/features/supervisor/data/supervisor_file_logs.dart';
import 'package:dev_stack/features/supervisor/domain/supervisor_program.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test(
    'open rejects a directory at the program log path before returning',
    () async {
      final dir = await Directory.systemTemp.createTemp('supervisor_logs_');
      addTearDown(() => dir.delete(recursive: true));
      await Directory(p.join(dir.path, 'supervisor', 'worker.log'))
          .create(recursive: true);
      final logs = SupervisorFileLogs(baseDirectory: () => dir.path);
      final program = SupervisorProgram(name: 'worker', command: 'unused');

      expect(() => logs.open(program), throwsA(isA<FileSystemException>()));
    },
  );

  test('reopening a program log appends timestamped lines', () async {
    final dir = await Directory.systemTemp.createTemp('supervisor_logs_');
    addTearDown(() => dir.delete(recursive: true));
    final logs = SupervisorFileLogs(baseDirectory: () => dir.path);
    final program = SupervisorProgram(name: 'worker', command: 'unused');
    final at = DateTime.utc(2026, 12, 15);
    final first = logs.open(program)..writeLine(at, 'output');
    await first.close();
    final second = logs.open(program)..writeLine(at, '[ERROR] stderr');
    await second.close();
    final file = File(p.join(dir.path, 'supervisor', 'worker.log'));
    expect(await file.readAsLines(), [
      '[2026-12-15T00:00:00.000Z] output',
      '[2026-12-15T00:00:00.000Z] [ERROR] stderr',
    ]);
  });
}
