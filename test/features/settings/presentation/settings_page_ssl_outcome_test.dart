import 'package:dev_stack/core/services/ssl_bindings.dart';
import 'package:dev_stack/features/apps/data/apps_provider.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/settings/data/settings_provider.dart';
import 'package:dev_stack/features/settings/domain/app_settings.dart';
import 'package:dev_stack/features/settings/presentation/providers/settings_controller.dart';
import 'package:dev_stack/features/settings/presentation/providers/settings_dependencies.dart';
import 'package:dev_stack/features/settings/presentation/settings_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:toastification/toastification.dart';

class _StaticSettingsNotifier extends Settings {
  _StaticSettingsNotifier(this._settings);
  final AppSettings _settings;

  @override
  Future<AppSettings> build() => Future.value(_settings);
}

class _StaticAppsNotifier extends Apps {
  @override
  Future<List<AppModel>> build() => Future.value([]);
}

/// What the scripted certificate actions did, kept outside the notifier so the
/// test can configure the outcome and inspect the calls.
final class _Outcome {
  bool installFails = true;
  final List<String> calls = [];
}

final _outcome = _Outcome();

/// Scripted certificate outcome, reactive so the page's status projection
/// observes each action's result.
final _sslOutcomeProvider = NotifierProvider<_SslOutcome, AsyncValue<bool>>(
  _SslOutcome.new,
);

final class _SslOutcome extends Notifier<AsyncValue<bool>> {
  @override
  AsyncValue<bool> build() => const AsyncData(false);

  void install() {
    _outcome.calls.add('install');
    state = _outcome.installFails
        ? AsyncError('failed', StackTrace.current)
        : const AsyncData(true);
  }

  void uninstall() {
    _outcome.calls.add('uninstall');
    state = _outcome.installFails
        ? AsyncError('failed', StackTrace.current)
        : const AsyncData(false);
  }

  void begin() {
    _outcome.calls.add('begin');
    state = const AsyncData(false);
  }
}

SslActions _scriptedActions(_SslOutcome outcome) => SslActions(
  install: ({required askPermission, required onProgress}) async =>
      outcome.install(),
  uninstall: () async => outcome.uninstall(),
  hasError: () => outcome.state.hasError,
  begin: outcome.begin,
);

/// Runtime status derived from the scripted actions in the same container, so
/// a failure is an error frame and a success is a data frame.
final class _ScriptedRuntime extends SslRuntimeStatusNotifier {
  _ScriptedRuntime() : super(sslServiceProvider);

  @override
  AsyncValue<bool> build() {
    final outcome = ref.watch(_sslOutcomeProvider);
    return outcome.hasError
        ? AsyncError(outcome.error!, outcome.stackTrace!)
        : AsyncData(outcome.value ?? false);
  }
}

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    _outcome.installFails = true;
    _outcome.calls.clear();
  });

  testWidgets(
    'a failed install followed by a successful one reports success, not the old error',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 1400));
      addTearDown(() => tester.binding.setSurfaceSize(const Size(800, 600)));

      final settings = AppSettings()..isSslInstalled = false;
      final container = ProviderContainer.test(
        overrides: [
          settingsProvider.overrideWith(
            () => _StaticSettingsNotifier(settings),
          ),
          appsProvider.overrideWith(() => _StaticAppsNotifier()),
          settingsSourceProvider.overrideWith(
            (ref) => ref.watch(settingsProvider),
          ),
          phpVersionsProvider.overrideWithValue(const []),
          sslActionsProvider.overrideWith(
            (ref) => _scriptedActions(ref.watch(_sslOutcomeProvider.notifier)),
          ),
          sslRuntimeStatusProvider.overrideWith(_ScriptedRuntime.new),
        ],
      );
      addTearDown(container.dispose);
      final scope = UncontrolledProviderScope(
        container: container,
        child: ToastificationWrapper(
          child: const MaterialApp(home: Scaffold(body: SettingsPage())),
        ),
      );

      await tester.pumpWidget(scope);
      await tester.pumpAndSettle();

      // Drag the System Information section into view and install once: the
      // scripted action fails, so the page shows the error status.
      await tester.dragUntilVisible(
        find.text('Install'),
        find.byType(SingleChildScrollView).first,
        const Offset(0, -200),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Install'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      expect(container.read(sslStatusProvider).failed, isTrue);

      // The failed action leaves an error dialog on screen; dismiss it before
      // trying again, as a user would.
      expect(find.text('SSL Root Certificate failed'), findsOneWidget);
      await tester.tap(find.text('CLOSE'));
      await tester.pumpAndSettle();

      // The second attempt succeeds: the outcome is cleared before the action
      // and the page reports success.
      _outcome.installFails = false;
      await tester.tap(find.text('Install'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      expect(container.read(sslStatusProvider).failed, isFalse);
      expect(_outcome.calls.where((call) => call == 'begin').length, 2);

      // Let the toast timers expire so none outlives the widget tree.
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
    },
  );
}
