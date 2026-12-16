import 'dart:async';

import 'package:dev_stack/shared/utils/batch_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CancelToken', () {
    test('starts not cancelled', () {
      expect(CancelToken().isCancelled, isFalse);
    });

    test('cancel() sets isCancelled', () {
      final token = CancelToken();
      token.cancel();
      expect(token.isCancelled, isTrue);
    });

    test('cancel() is idempotent', () {
      final token = CancelToken();
      token.cancel();
      token.cancel();
      expect(token.isCancelled, isTrue);
    });

    test('whenCancelled completes only after cancel()', () async {
      final token = CancelToken();
      var completed = false;
      final waiter = token.whenCancelled.then((_) => completed = true);

      await Future<void>.delayed(Duration.zero);
      expect(completed, isFalse, reason: 'the flag has not flipped yet');

      token.cancel();
      await waiter;
      expect(completed, isTrue);
    });

    test('whenCancelled after cancel() resolves immediately', () async {
      final token = CancelToken()..cancel();
      // No deadlock: a blocking adapter that subscribes late still aborts.
      await token.whenCancelled.timeout(const Duration(seconds: 1));
    });

    test('all waiters observe the same cancellation', () async {
      final token = CancelToken();
      final first = token.whenCancelled;
      final second = token.whenCancelled;
      token.cancel();
      await Future.wait([first, second]);
    });

    test('an uncancelled token never completes whenCancelled', () async {
      final token = CancelToken();
      var completed = false;
      unawaited(token.whenCancelled.then((_) => completed = true));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(completed, isFalse);
      expect(token.isCancelled, isFalse);
    });
  });

  group('BatchProgress.fraction', () {
    test('is 0 when total is 0', () {
      const p = BatchProgress(
        current: 0,
        total: 0,
        currentLabel: '',
        phase: BatchPhase.processing,
      );
      expect(p.fraction, 0.0);
    });

    test('is current/total otherwise', () {
      const p = BatchProgress(
        current: 3,
        total: 6,
        currentLabel: 'a.test',
        phase: BatchPhase.processing,
      );
      expect(p.fraction, 0.5);
    });
  });
}
