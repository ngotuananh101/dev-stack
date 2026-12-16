import 'package:dev_stack/core/utils/circular_log_buffer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('evicts oldest lines at the cap and returns detached snapshots', () {
    final buffer = CircularLogBuffer(maxLines: 5);
    for (var i = 0; i < 10; i++) {
      buffer.add('Line $i');
    }
    expect(buffer.lines, ['Line 5', 'Line 6', 'Line 7', 'Line 8', 'Line 9']);
    buffer.lines.clear();
    expect(buffer.lines.first, 'Line 5');
    buffer.clear();
    expect(buffer.lines, isEmpty);
  });
}
