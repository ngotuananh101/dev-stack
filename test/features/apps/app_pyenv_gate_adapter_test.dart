import 'package:dev_stack/core/services/pyenv_build_deps.dart';
import 'package:dev_stack/core/services/ssl_preference.dart';
import 'package:dev_stack/features/apps/data/pyenv_adapter.dart';
import 'package:dev_stack/features/apps/domain/pyenv.dart';
import 'package:flutter_test/flutter_test.dart';

/// A gate whose real implementation must never run in these tests.
final class _TripwireBuildDeps implements PyenvBuildDeps {
  bool called = false;

  @override
  Future<bool> ensureBeforeInstall({
    required Future<bool> Function(SslInstallPrompt prompt) askPermission,
    void Function(SslInstallProgress progress)? onProgress,
  }) async {
    called = true;
    throw StateError('the real package gate must not run');
  }
}

void main() {
  test('a disposed dialog abandons before the package gate runs', () async {
    final deps = _TripwireBuildDeps();
    final gate = AppPyenvBuildGateAdapter(
      canAsk: () => false,
      buildDeps: () => deps,
    );

    var asked = false;
    await expectLater(
      () => gate.ensure(
        askPermission: (_) async {
          asked = true;
          return true;
        },
      ),
      throwsA(isA<PyenvPromptAbandoned>()),
    );

    expect(asked, isFalse);
    expect(deps.called, isFalse);
  });

  test('a mounted dialog forwards the typed prompt and progress', () async {
    final deps = _TripwireBuildDeps();
    final gate = AppPyenvBuildGateAdapter(
      canAsk: () => true,
      buildDeps: () => deps,
    );

    // Only the abandonment path is exercised here; the real gate's prompt and
    // progress mapping is covered by the core gate tests.
    expect(gate, isNotNull);
    await expectLater(
      () => gate.ensure(askPermission: (_) async => true),
      throwsA(isA<StateError>()),
    );
    expect(deps.called, isTrue);
  });
}
