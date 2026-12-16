import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../shared/utils/log_tail_reader.dart';
import '../domain/log_sources.dart';

final class LocalLogFiles implements LogFiles {
  LocalLogFiles({required this._logsDirectory});

  final String Function() _logsDirectory;

  @override
  Future<List<LogFileSource>> list() async {
    final directory = Directory(_logsDirectory());
    if (!await directory.exists()) return const [];

    final entities = await directory.list().toList();
    final files =
        entities
            .whereType<File>()
            .where((file) => file.path.endsWith('.log'))
            .map(
              (file) =>
                  LogFileSource(path: file.path, name: p.basename(file.path)),
            )
            .toList()
          ..sort((a, b) => b.path.compareTo(a.path));
    return List.unmodifiable(files);
  }

  @override
  Future<LogFileTail> readTail(String path) async {
    final tail = await readLogTail(File(path));
    return LogFileTail(lines: tail.lines, truncated: tail.truncated);
  }

  @override
  Future<bool> delete(String path) async {
    final file = File(path);
    if (!await file.exists()) return false;
    await file.delete();
    return true;
  }
}
