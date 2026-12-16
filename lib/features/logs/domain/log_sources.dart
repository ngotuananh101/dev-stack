final class ServiceLogSource {
  ServiceLogSource({
    required this.id,
    required this.name,
    required this.isRunning,
    required List<String> lines,
  }) : lines = List.unmodifiable(lines);

  final String id;
  final String name;
  final bool isRunning;
  final List<String> lines;
}

final class LogFileSource {
  const LogFileSource({required this.path, required this.name});

  final String path;
  final String name;
}

final class LogFileTail {
  LogFileTail({required List<String> lines, required this.truncated})
    : lines = List.unmodifiable(lines);

  final List<String> lines;
  final bool truncated;
}

abstract interface class LogFiles {
  Future<List<LogFileSource>> list();
  Future<LogFileTail> readTail(String path);

  /// Returns false if the file is already absent.
  Future<bool> delete(String path);
}
