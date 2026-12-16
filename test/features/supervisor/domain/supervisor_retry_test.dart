import 'package:dev_stack/features/supervisor/domain/supervisor_program.dart';
import 'package:dev_stack/features/supervisor/domain/supervisor_retry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('retry window includes its exact cutoff and expires older attempts', () {
    final program = SupervisorProgram(
      name: 'worker',
      command: 'fixture',
      maxRestarts: 1,
      restartWindowSeconds: 10,
      restartDelaySeconds: 2,
    );
    final first = DateTime.utc(2026, 12, 15);
    expect(
      nextSupervisorRetry(program, [
        first,
      ], first.add(const Duration(seconds: 10))),
      isNull,
    );
    expect(
      nextSupervisorRetry(program, [
        first,
      ], first.add(const Duration(seconds: 10, microseconds: 1))),
      const Duration(seconds: 2),
    );
  });

  test('retry delay doubles, caps at 60 seconds, and clamps negatives', () {
    final program = SupervisorProgram(
      name: 'worker',
      command: 'fixture',
      maxRestarts: 20,
      restartDelaySeconds: 2,
    );
    final now = DateTime.utc(2026, 12, 15);
    final history = <DateTime>[];
    expect(
      [
        for (var i = 0; i < 7; i++)
          nextSupervisorRetry(program, history, now)?.inSeconds,
      ],
      [2, 4, 8, 16, 32, 60, 60],
    );
    program.restartDelaySeconds = -2;
    expect(nextSupervisorRetry(program, [], now), Duration.zero);
  });
}
