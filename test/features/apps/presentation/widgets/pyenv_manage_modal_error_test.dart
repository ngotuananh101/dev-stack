import 'package:dev_stack/app/providers/apps_bindings.dart';
import 'package:dev_stack/core/services/log_service.dart';
import 'package:dev_stack/features/apps/data/apps_provider.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/apps/domain/pyenv.dart';
import 'package:dev_stack/features/apps/presentation/widgets/pyenv_manage_modal.dart';
import 'package:dev_stack/shared/widgets/app_button.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../helpers/offline_app_ports.dart';

final class _StaticApps extends Apps {
  _StaticApps(this._apps);

  final List<AppModel> _apps;

  @override
  Future<List<AppModel>> build() async => _apps;
}

final class _RecordingLog extends LogService {
  _RecordingLog() : super(logDir: '/unused');

  final List<String> errors = [];

  @override
  Future<void> error(String message) async => errors.add(message);
}

final class _FlakyPyenv implements AppPyenv {
  _FlakyPyenv({this.installable = const ['3.13.1', '3.12.4']});

  final List<String> installable;
  bool failState = false;
  bool failInstallable = false;
  int installableReads = 0;

  @override
  Future<AppPyenvState> readState() async {
    if (failState) throw StateError('pyenv versions failed');
    return const AppPyenvState(
      installedVersions: ['3.12.4'],
      activeVersion: '3.12.4',
    );
  }

  @override
  Future<List<String>> getInstallableVersions() async {
    installableReads++;
    if (failInstallable) throw Exception('pyenv install -l failed');
    return installable;
  }

  @override
  Future<void> installVersion(String version) async {}

  @override
  Future<void> uninstallVersion(String version) async {}

  @override
  Future<void> globalVersion(String version) async {}
}

void main() {
  final app = AppModel(
    appId: 'python',
    name: 'Python',
    categories: const ['runtime'],
    versions: const ['3.12'],
  );

  Future<void> pumpModal(
    WidgetTester tester, {
    required AppPyenv pyenv,
    required LogService logService,
    bool settle = true,
  }) async {
    await tester.binding.setSurfaceSize(const Size(1080, 720));
    addTearDown(() => tester.binding.setSurfaceSize(const Size(800, 600)));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...appsOverrides(
            feed: RecordingOfflineCatalogFeed(),
            logInfo: (_) {},
            pyenv: pyenv,
          ),
          logServiceProvider.overrideWithValue(logService),
          appsProvider.overrideWith(() => _StaticApps([app])),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: PyenvManageModal(app: app, onClose: () {}),
          ),
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump();
    }
  }

  testWidgets('failed installable versions load shows an error and retries', (
    tester,
  ) async {
    final pyenv = _FlakyPyenv()..failInstallable = true;
    final log = _RecordingLog();
    await pumpModal(tester, pyenv: pyenv, logService: log);

    expect(find.text('Failed to load versions'), findsOneWidget);
    expect(find.text('Exception: pyenv install -l failed'), findsOneWidget);
    expect(find.text('No versions available to install'), findsNothing);
    expect(
      log.errors.where(
        (line) => line.contains('Failed to load installable Python versions'),
      ),
      hasLength(1),
    );

    pyenv.failInstallable = false;
    final retry = find.byWidgetPredicate(
      (w) => w is AppButton && w.label == 'Retry',
    );
    expect(retry, findsOneWidget);
    await tester.tap(retry);
    await tester.pumpAndSettle();

    expect(find.text('Failed to load versions'), findsNothing);
    expect(find.text('3.13.1'), findsOneWidget);
    expect(find.text('3.12.4'), findsWidgets);
    expect(pyenv.installableReads, 2);
  });

  testWidgets(
    'empty installable versions show an empty state, not a blank pane',
    (tester) async {
      final pyenv = _FlakyPyenv(installable: const []);
      final log = _RecordingLog();
      await pumpModal(tester, pyenv: pyenv, logService: log);

      expect(find.text('No versions available to install'), findsOneWidget);
      expect(find.text('Failed to load versions'), findsNothing);
      expect(log.errors, isEmpty);
    },
  );

  testWidgets('failed installed versions load shows an error and retries', (
    tester,
  ) async {
    final pyenv = _FlakyPyenv()..failState = true;
    final log = _RecordingLog();
    await pumpModal(tester, pyenv: pyenv, logService: log);

    expect(find.text('Failed to load installed versions'), findsOneWidget);
    expect(find.text('Bad state: pyenv versions failed'), findsOneWidget);

    pyenv.failState = false;
    final retry = find.byWidgetPredicate(
      (w) => w is AppButton && w.label == 'Retry',
    );
    expect(retry, findsOneWidget);
    await tester.tap(retry);
    await tester.pumpAndSettle();

    expect(find.text('Failed to load installed versions'), findsNothing);
    expect(find.text('3.12.4'), findsWidgets);
  });
}
