import 'dart:io';

import 'package:path/path.dart' as p;

import '../domain/supervisor_process.dart';
import '../domain/supervisor_program.dart';

final class SupervisorFileLogs {
  final String Function() baseDirectory;

  const SupervisorFileLogs({required this.baseDirectory});

  SupervisorLogSink open(SupervisorProgram program) {
    final dir = Directory(p.join(baseDirectory(), 'supervisor'));
    if (!dir.existsSync()) dir.createSync(recursive: true);
    // Open the actual handle before spawning, not a deferred IOSink.
    final file = File(p.join(dir.path, '${program.name}.log'));
    return _FileLogSink(file.openSync(mode: FileMode.append));
  }
}

final class _FileLogSink implements SupervisorLogSink {
  final RandomAccessFile _file;
  Future<void> _writes = Future<void>.value();
  Future<void>? _closing;
  bool _writeFailed = false;

  _FileLogSink(this._file);

  @override
  void writeLine(DateTime at, String line) {
    if (_closing != null || _writeFailed) return;
    _writes = _writes.then((_) async {
      if (_writeFailed) return;
      try {
        await _file.writeString('[${at.toIso8601String()}] $line\n');
      } catch (_) {
        // Stop queueing disk output; the runtime retains its bounded log.
        _writeFailed = true;
      }
    });
  }

  @override
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    await _writes;
    try {
      await _file.close();
    } catch (_) {
      // File logging is best effort.
    }
  }
}
