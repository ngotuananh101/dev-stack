import 'dart:collection';

/// A bounded history shared by long-running process log viewers.
class CircularLogBuffer {
  final int maxLines;
  final Queue<String> _queue = Queue<String>();

  CircularLogBuffer({this.maxLines = 1000});

  void add(String line) {
    if (_queue.length >= maxLines) _queue.removeFirst();
    _queue.addLast(line);
  }

  void clear() => _queue.clear();

  List<String> get lines => _queue.toList();
}
