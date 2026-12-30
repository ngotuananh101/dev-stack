import 'dart:async';

import 'package:dev_stack/features/sites/domain/site_folders.dart';
import 'package:dev_stack/features/sites/domain/site_model.dart';
import 'package:dev_stack/features/sites/presentation/providers/sites_controller.dart';
import 'package:dev_stack/features/sites/presentation/providers/sites_dependencies.dart';
import 'package:dev_stack/features/sites/presentation/sites_page.dart';
import 'package:dev_stack/features/sites/presentation/widgets/batch_progress_dialog.dart';
import 'package:dev_stack/shared/utils/batch_models.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:toastification/toastification.dart';

import '../../../helpers/site_runtime_fixture.dart';

/// Serves a scripted Sites list and records the batch intent the page sends.
///
/// The page's own progress/mounted lifecycle is the subject here, so this fake
/// returns scripted outcomes instead of launching a process or writing a file.
final class _BatchSpy {
  Future<BatchResult> Function(
    void Function(BatchProgress) onProgress,
    CancelToken token,
  )?
  onCreate;
  Future<BatchResult> Function(
    void Function(BatchProgress) onProgress,
    CancelToken token,
  )?
  onDelete;

  List<SiteFolder> folders = const [];
  final List<CancelToken> tokens = [];
  final List<String> templates = [];
  int deleteCalls = 0;
  int createCalls = 0;
}

/// Keeps the recorder off the notifier itself: the lint forbids public
/// properties on a provider notifier, and this file reaches it directly.
final class _BatchSpyController extends SitesController {
  _BatchSpyController(this._sites);

  final List<SiteModel> _sites;
  final _BatchSpy spy = _BatchSpy();

  @override
  Future<List<SiteModel>> build() async => _sites;

  @override
  List<SiteFolder> listDirectSubfolders(String path) => spy.folders;

  @override
  Future<BatchResult> deleteSitesBatch(
    List<int> ids, {
    void Function(BatchProgress)? onProgress,
    CancelToken? cancel,
  }) {
    spy.deleteCalls++;
    spy.tokens.add(cancel!);
    return spy.onDelete!(onProgress!, cancel);
  }

  @override
  Future<BatchResult> createSitesFromFolders({
    required List<SiteFolder> folders,
    required String template,
    void Function(BatchProgress)? onProgress,
    CancelToken? cancel,
  }) {
    spy.createCalls++;
    spy.templates.add(template);
    spy.tokens.add(cancel!);
    return spy.onCreate!(onProgress!, cancel);
  }
}

/// Reports the directory the user picked; a `null` [uri] means they cancelled.
final class _TestPicker extends FilePickerPlatform {
  _TestPicker(this.uri);

  final Uri? uri;

  @override
  Future<Uri?> pickDirectory({
    String? dialogTitle,
    String? initialDirectory,
    AndroidOptions androidOptions = const AndroidOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => uri;
}

/// A picker whose answer the test delivers after the page may already be gone.
final class _DeferredPicker extends FilePickerPlatform {
  final completer = Completer<Uri?>();

  @override
  Future<Uri?> pickDirectory({
    String? dialogTitle,
    String? initialDirectory,
    AndroidOptions androidOptions = const AndroidOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) => completer.future;
}

List<Override> _overrides(_BatchSpyController controller, FakeSiteRuntime r) =>
    [
      sitesProvider.overrideWith(() => controller),
      siteRuntimeProvider.overrideWithValue(r),
      siteTemplateSourceProvider.overrideWithValue(
        const AsyncValue.data('{{folder}}.test'),
      ),
    ];

/// The page, allowed to be swapped out mid-flow so tests can dispose it while
/// a picker, confirmation or batch is still pending.
final class _PageHost extends StatelessWidget {
  const _PageHost({required this.visible});

  final ValueListenable<bool> visible;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: visible,
    builder: (context, shown, _) =>
        shown ? const Scaffold(body: SitesPage()) : const SizedBox.shrink(),
  );
}

/// Wraps the page the way `main.dart` wraps the app: `toastification.show`
/// needs its wrapper above the MaterialApp, and the dialog routes live on the
/// root navigator so they outlive a page-only unmount.
Widget _host({
  required _BatchSpyController controller,
  required FakeSiteRuntime runtime,
  required ValueNotifier<bool> visible,
  GlobalKey<NavigatorState>? navigatorKey,
}) {
  return ProviderScope(
    overrides: _overrides(controller, runtime),
    child: ToastificationWrapper(
      child: MaterialApp(
        navigatorKey: navigatorKey,
        home: _PageHost(visible: visible),
      ),
    ),
  );
}

SiteModel _site(int id, String domain) => SiteModel(
  id: id,
  domain: domain,
  rootDir: '/projects/$domain',
  siteType: 'php',
  phpVersion: '8.2',
  useSsl: true,
);

const _twoFolders = [
  SiteFolder(name: 'alpha', path: '/projects/alpha'),
  SiteFolder(name: 'beta', path: '/projects/beta'),
];

/// Taps the confirm button and lets the alert's dismissal finish.
Future<void> _confirm(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 250));
}

/// Lets the toast that reports a finished batch appear.
Future<void> _settleToast(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(milliseconds: 700));
}

/// Runs past the toast's own close timer so no pending timer outlives a test.
Future<void> _drainToast(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 4));
  await tester.pump(const Duration(milliseconds: 700));
}

void main() {
  late ValueNotifier<bool> visible;
  late FilePickerPlatform originalPicker;

  setUp(() {
    visible = ValueNotifier<bool>(true);
    originalPicker = FilePickerPlatform.instance;
  });

  // Restore in tearDown rather than addTearDown: a test body that records its
  // own teardown after this one would otherwise run later, and the framework
  // asserts during post-test invariants that a replaced platform is restored.
  tearDown(() {
    visible.dispose();
    FilePickerPlatform.instance = originalPicker;
  });

  Future<FakeSiteRuntime> pumpPage(
    WidgetTester tester,
    _BatchSpyController controller, {
    GlobalKey<NavigatorState>? navigatorKey,
  }) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(const Size(800, 600)));
    final runtime = FakeSiteRuntime();
    addTearDown(runtime.dispose);
    await tester.pumpWidget(
      _host(
        controller: controller,
        runtime: runtime,
        visible: visible,
        navigatorKey: navigatorKey,
      ),
    );
    await tester.pumpAndSettle();
    return runtime;
  }

  testWidgets(
    'Sites keeps selection across pages and selects all filtered rows',
    (tester) async {
      await pumpPage(
        tester,
        _BatchSpyController([
          for (var id = 1; id <= 30; id++) _site(id, 'project-$id.test'),
          _site(31, 'other.test'),
        ]),
      );
      final boxes = find.byType(Checkbox);
      await tester.tap(boxes.at(1));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.chevron_right));
      await tester.pumpAndSettle();
      expect(tester.widget<Checkbox>(boxes.at(1)).value, isFalse);
      expect(find.text('Delete (1)'), findsOneWidget);

      // The filtered list still spans multiple pages. Search returns to page 1.
      await tester.enterText(find.byType(TextField), 'project-');
      await tester.pumpAndSettle();
      expect(tester.widget<Checkbox>(boxes.at(1)).value, isTrue);
      await tester.tap(boxes.first);
      await tester.pumpAndSettle();
      expect(find.text('Delete (30)'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.chevron_right));
      await tester.pumpAndSettle();
      expect(
        tester.widgetList<Checkbox>(boxes).every((box) => box.value!),
        isTrue,
      );
    },
  );

  testWidgets('bulk delete reports its result and closes only its own '
      'progress route', (tester) async {
    final controller = _BatchSpyController([
      _site(1, 'a.test'),
      _site(2, 'b.test'),
    ]);
    controller.spy.onDelete = (progress, token) async {
      progress(
        const BatchProgress(
          current: 1,
          total: 2,
          currentLabel: 'a.test',
          phase: BatchPhase.processing,
        ),
      );
      return const BatchResult(succeeded: 2);
    };
    await pumpPage(tester, controller);

    await tester.tap(find.byType(Checkbox).first);
    await tester.pump();
    await tester.tap(find.text('Delete (2)'));
    await tester.pumpAndSettle();
    expect(find.text('Bulk Delete Sites'), findsOneWidget);

    await _confirm(tester, 'DELETE ALL');
    await tester.pumpAndSettle();

    // The progress route was removed, not the page under it.
    expect(controller.spy.deleteCalls, 1);
    expect(find.byType(BatchProgressDialog), findsNothing);
    expect(find.text('Delete (2)'), findsNothing);
    expect(find.byType(SitesPage), findsOneWidget);

    await _settleToast(tester);
    expect(find.text('Bulk delete finished. Deleted 2 sites.'), findsOneWidget);
    await _drainToast(tester);
  });

  testWidgets('explicit cancel reaches the workflow and is reported', (
    tester,
  ) async {
    final controller = _BatchSpyController([_site(1, 'a.test')]);
    // Return only after the user pressed Cancel in the progress dialog, so the
    // token the workflow sees is the one the button set.
    final started = Completer<void>();
    controller.spy.onDelete = (progress, token) async {
      started.complete();
      while (!token.isCancelled) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      return const BatchResult(succeeded: 0, cancelled: true);
    };
    await pumpPage(tester, controller);

    await tester.tap(find.byType(Checkbox).first);
    await tester.pump();
    await tester.tap(find.text('Delete (1)'));
    await tester.pumpAndSettle();
    await _confirm(tester, 'DELETE ALL');
    await started.future;
    await tester.pump();

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(controller.spy.tokens.single.isCancelled, isTrue);
    expect(find.byType(BatchProgressDialog), findsNothing);
    await _settleToast(tester);
    expect(
      find.text('Bulk delete finished. Deleted 0 sites. (Cancelled)'),
      findsOneWidget,
    );
    await _drainToast(tester);
  });

  testWidgets('a thrown batch cleans up progress, keeps the original error, '
      'and never cancels on its own', (tester) async {
    final controller = _BatchSpyController([_site(1, 'a.test')]);
    final failure = StateError('disk full');
    controller.spy.onDelete = (progress, token) async => throw failure;
    await pumpPage(tester, controller);

    // The workflow's error escapes the page's async callback. The framework
    // reports it (it is not queued for `takeException`), so observe the
    // zone's uncaught-error boundary to keep the exact error identity.
    final errors = <Object>[];
    await runZonedGuarded(() async {
      await tester.tap(find.byType(Checkbox).first);
      await tester.pump();
      await tester.tap(find.text('Delete (1)'));
      await tester.pumpAndSettle();
      await _confirm(tester, 'DELETE ALL');
      await tester.pumpAndSettle();
      await tester.idle();
    }, (error, stack) => errors.add(error));

    // The error surfaced unchanged: the page did not swallow or replace it,
    // exactly as before the helper existed.
    expect(errors, [same(failure)]);

    // Progress cleanup still ran, and no error modal was invented for it.
    expect(find.byType(BatchProgressDialog), findsNothing);
    expect(find.text('Batch operation failed'), findsNothing);
    expect(find.textContaining('disk full'), findsNothing);
    expect(find.byType(SitesPage), findsOneWidget);
    // Failure must not invent a cancellation: the token stays untouched.
    expect(controller.spy.tokens.single.isCancelled, isFalse);
  });

  testWidgets('cancelling the directory picker starts no batch', (
    tester,
  ) async {
    FilePickerPlatform.instance = _TestPicker(null);
    final controller = _BatchSpyController([_site(1, 'a.test')])
      ..spy.folders = _twoFolders;
    await pumpPage(tester, controller);

    await tester.tap(find.text('Batch Create'));
    await tester.pumpAndSettle();

    expect(find.text('Batch Create Sites'), findsNothing);
    expect(controller.spy.createCalls, 0);
  });

  testWidgets('batch create resolves the template and reports its result', (
    tester,
  ) async {
    FilePickerPlatform.instance = _TestPicker(Uri.directory('/projects'));
    final controller = _BatchSpyController([_site(1, 'a.test')])
      ..spy.folders = _twoFolders;
    controller.spy.onCreate = (progress, token) async =>
        const BatchResult(succeeded: 2);
    await pumpPage(tester, controller);

    await tester.tap(find.text('Batch Create'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Found 2 folders.'), findsOneWidget);
    await _confirm(tester, 'CREATE ALL');
    await tester.pumpAndSettle();

    expect(controller.spy.createCalls, 1);
    expect(controller.spy.templates, ['{{folder}}.test']);
    expect(find.byType(BatchProgressDialog), findsNothing);
    await _settleToast(tester);
    expect(
      find.text('Batch creation finished. Created 2 sites.'),
      findsOneWidget,
    );
    await _drainToast(tester);
  });

  testWidgets('a picker that answers after the page unmounts starts nothing', (
    tester,
  ) async {
    final picker = _DeferredPicker();
    FilePickerPlatform.instance = picker;
    final controller = _BatchSpyController([_site(1, 'a.test')])
      ..spy.folders = _twoFolders;
    await pumpPage(tester, controller);

    await tester.tap(find.text('Batch Create'));
    await tester.pump();
    // The page goes away while the native picker is still open.
    visible.value = false;
    await tester.pumpAndSettle();

    picker.completer.complete(Uri.directory('/projects'));
    await tester.pumpAndSettle();

    expect(controller.spy.createCalls, 0);
    expect(controller.spy.folders, _twoFolders);
    expect(tester.takeException(), isNull);
  });

  testWidgets('confirming after the page unmounts starts nothing', (
    tester,
  ) async {
    final controller = _BatchSpyController([
      _site(1, 'a.test'),
      _site(2, 'b.test'),
    ]);
    controller.spy.onDelete = (progress, token) async =>
        const BatchResult(succeeded: 2);
    await pumpPage(tester, controller);

    await tester.tap(find.byType(Checkbox).first);
    await tester.pump();
    await tester.tap(find.text('Delete (2)'));
    await tester.pumpAndSettle();
    expect(find.text('Bulk Delete Sites'), findsOneWidget);

    // The page is disposed while its confirmation is still on the navigator.
    visible.value = false;
    await tester.pumpAndSettle();

    await _confirm(tester, 'DELETE ALL');
    await tester.pumpAndSettle();

    expect(controller.spy.deleteCalls, 0);
    expect(find.byType(BatchProgressDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a batch finishing after the page unmounts still removes its '
      'progress route', (tester) async {
    final controller = _BatchSpyController([_site(1, 'a.test')]);
    final finish = Completer<BatchResult>();
    controller.spy.onDelete = (progress, token) => finish.future;
    await pumpPage(tester, controller);

    await tester.tap(find.byType(Checkbox).first);
    await tester.pump();
    await tester.tap(find.text('Delete (1)'));
    await tester.pumpAndSettle();
    await _confirm(tester, 'DELETE ALL');
    await tester.pumpAndSettle();
    expect(find.byType(BatchProgressDialog), findsOneWidget);

    visible.value = false;
    await tester.pumpAndSettle();

    finish.complete(const BatchResult(succeeded: 1));
    await tester.pumpAndSettle();

    // The page's own effects are skipped, but its progress route does not
    // linger over whatever the user navigated to.
    expect(find.byType(BatchProgressDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('finishing a batch never pops a route opened on top', (
    tester,
  ) async {
    final navigatorKey = GlobalKey<NavigatorState>();
    final controller = _BatchSpyController([_site(1, 'a.test')]);
    final finish = Completer<BatchResult>();
    controller.spy.onDelete = (progress, token) => finish.future;
    await pumpPage(tester, controller, navigatorKey: navigatorKey);

    await tester.tap(find.byType(Checkbox).first);
    await tester.pump();
    await tester.tap(find.text('Delete (1)'));
    await tester.pumpAndSettle();
    await _confirm(tester, 'DELETE ALL');
    await tester.pumpAndSettle();
    expect(find.byType(BatchProgressDialog), findsOneWidget);

    // The user navigates on top of the blocking progress dialog.
    navigatorKey.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('unrelated route')),
      ),
    );
    await tester.pumpAndSettle();
    finish.complete(const BatchResult(succeeded: 1));
    await tester.pumpAndSettle();

    expect(find.text('unrelated route'), findsOneWidget);
    expect(find.byType(SitesPage), findsNothing);
    await _drainToast(tester);
  });
}
