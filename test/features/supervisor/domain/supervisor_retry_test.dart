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
    const first = Duration(seconds: 7);
    expect(
      nextSupervisorRetry(program, [first], const Duration(seconds: 10)),
      isNull,
    );
    expect(
      nextSupervisorRetry(program, [
        first,
      ], const Duration(seconds: 10, microseconds: 1)),
      const Duration(seconds: 2),
    );
  });

  test('only exits outside the cumulative runtime window expire', () {
    final program = SupervisorProgram(
      name: 'worker',
      command: 'fixture',
      maxRestarts: 2,
      restartWindowSeconds: 10,
      restartDelaySeconds: 2,
    );
    final history = <Duration>[];
    // Exits at 1, 7 and 12 seconds of runtime: only the first expires.
    expect(
      [
        for (final seconds in [1, 6, 5, 1])
          nextSupervisorRetry(
            program,
            history,
            Duration(seconds: seconds),
          )?.inSeconds,
      ],
      [2, 4, 4, null],
    );
  });

  test('retry delay doubles, caps at 60 seconds, and clamps negatives', () {
    final program = SupervisorProgram(
      name: 'worker',
      command: 'fixture',
      maxRestarts: 20,
      restartDelaySeconds: 2,
    );
    final history = <Duration>[];
    expect(
      [
        for (var i = 0; i < 7; i++)
          nextSupervisorRetry(program, history, Duration.zero)?.inSeconds,
      ],
      [2, 4, 8, 16, 32, 60, 60],
    );
    program.restartDelaySeconds = -2;
    expect(nextSupervisorRetry(program, [], Duration.zero), Duration.zero);
  });
}
