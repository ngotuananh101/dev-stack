import 'package:dev_stack/features/logs/domain/log_sources.dart';

final class FakeLogFiles implements LogFiles {
  List<LogFileSource> sources = [];
  Future<LogFileTail> Function(String path)? onRead;
  Future<bool> Function(String path)? onDelete;
  int lists = 0;
  final reads = <String>[];
  final deletes = <String>[];

  @override
  Future<List<LogFileSource>> list() async {
    lists++;
    return List.unmodifiable(sources);
  }

  @override
  Future<LogFileTail> readTail(String path) async {
    reads.add(path);
    final read = onRead;
    return read == null
        ? LogFileTail(lines: [path], truncated: false)
        : await read(path);
  }

  @override
  Future<bool> delete(String path) async {
    deletes.add(path);
    final delete = onDelete;
    return delete == null ? false : await delete(path);
  }
}
