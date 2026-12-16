import 'dart:async';
import 'package:dev_stack/features/sites/domain/site_model.dart';
import 'package:dev_stack/features/sites/domain/site_runtime.dart';
import 'package:dev_stack/features/sites/presentation/providers/sites_controller.dart';
import 'package:dev_stack/features/sites/presentation/widgets/site_logs_modal.dart';
import 'package:dev_stack/features/sites/presentation/widgets/site_table.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

class FakeRuntime implements SiteRuntime {
  final StreamController<int> _controller = StreamController<int>.broadcast();
  final Set<int> _runningSites = {};
  int startCalls = 0;
  int stopCalls = 0;
  int restartCalls = 0;

  @override
  Stream<int> get statusStream => _controller.stream;

  @override
  bool isSiteRunning(int siteId) => _runningSites.contains(siteId);

  void setRunning(int siteId, bool running) {
    if (running) {
      _runningSites.add(siteId);
    } else {
      _runningSites.remove(siteId);
    }
    _controller.add(siteId);
  }

  @override
  Future<bool> startSite(SiteModel site) async {
    startCalls++;
    setRunning(site.id, true);
    return true;
  }

  @override
  Future<bool> stopSite(int siteId) async {
    stopCalls++;
    setRunning(siteId, false);
    return true;
  }

  @override
  Future<bool> restartSite(SiteModel site) async {
    restartCalls++;
    return true;
  }

  @override
  List<String> getLogBuffer(int siteId) => const [];

  @override
  Stream<String> getLogStream(int siteId) => const Stream.empty();

  @override
  void clearLogs(int siteId) {}

  @override
  Future<void> openLogFile(String domain) async {}

  @override
  Future<void> openTerminal(SiteModel site) async {}

  void dispose() => _controller.close();
}

List<Override> _overrides([FakeRuntime? runtime]) => [
  siteRuntimeProvider.overrideWithValue(runtime ?? FakeRuntime()),
];

void main() {
  testWidgets('SiteTable renders CLI badge, tooltip, and action buttons', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    final site = SiteModel(
      id: 12,
      domain: 'myapp.test',
      rootDir: '/my/project',
      siteType: 'cli',
      command: 'npm run dev',
      port: 3000,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: _overrides(),
        child: MaterialApp(
          home: Scaffold(
            body: SiteTable(
              sites: [site],
              selectedIds: const {},
              onEdit: (_) {},
              onToggleSelection: (_) {},
              onToggleAll: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Verify TYPE column CLI badge
    expect(find.text('CLI :3000'), findsOneWidget);

    // Verify action buttons
    expect(find.byIcon(LucideIcons.play), findsOneWidget);
    expect(find.byIcon(LucideIcons.rotateCw), findsOneWidget);
    expect(find.byIcon(LucideIcons.scrollText), findsOneWidget);

    // Verify rootDir is rendered with command tooltip
    expect(find.text('/my/project'), findsOneWidget);
    final tooltip = tester.widget<Tooltip>(
      find.byWidgetPredicate(
        (w) => w is Tooltip && w.message == 'Command: npm run dev',
      ),
    );
    expect(tooltip.message, 'Command: npm run dev');
  });

  testWidgets('SiteTable opens SiteLogsModal when clicking logs button', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    final site = SiteModel(
      id: 12,
      domain: 'myapp.test',
      rootDir: '/my/project',
      siteType: 'cli',
      command: 'npm run dev',
      port: 3000,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: _overrides(),
        child: MaterialApp(
          home: Scaffold(
            body: SiteTable(
              sites: [site],
              selectedIds: const {},
              onEdit: (_) {},
              onToggleSelection: (_) {},
              onToggleAll: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Tap logs button
    await tester.tap(find.byIcon(LucideIcons.scrollText));
    await tester.pumpAndSettle();

    // SiteLogsModal should be displayed
    expect(find.byType(SiteLogsModal), findsOneWidget);
    expect(find.text('Logs: myapp.test'), findsOneWidget);
  });

  testWidgets('SiteTable controls start, stop, and restart CLI site', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    final runtime = FakeRuntime();
    addTearDown(runtime.dispose);
    final site = SiteModel(
      id: 15,
      domain: 'cli-test.local',
      rootDir: '/path/to/app',
      siteType: 'cli',
      command: 'bun dev',
      port: 5000,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [siteRuntimeProvider.overrideWithValue(runtime)],
        child: MaterialApp(
          home: Scaffold(
            body: SiteTable(
              sites: [site],
              selectedIds: const {},
              onEdit: (_) {},
              onToggleSelection: (_) {},
              onToggleAll: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Initially stopped -> Play button present, Square button absent
    expect(find.byIcon(LucideIcons.play), findsOneWidget);
    expect(find.byIcon(LucideIcons.square), findsNothing);

    // Tap Play button -> starts site
    await tester.tap(find.byIcon(LucideIcons.play));
    await tester.pumpAndSettle();

    expect(runtime.startCalls, 1);
    expect(find.byIcon(LucideIcons.square), findsOneWidget);
    expect(find.byIcon(LucideIcons.play), findsNothing);

    // Tap Restart button while running -> calls restartSite
    await tester.tap(find.byIcon(LucideIcons.rotateCw));
    await tester.pumpAndSettle();
    expect(runtime.restartCalls, 1);

    // Tap Stop button (square) -> stops site
    await tester.tap(find.byIcon(LucideIcons.square));
    await tester.pumpAndSettle();

    expect(runtime.stopCalls, 1);
    expect(find.byIcon(LucideIcons.play), findsOneWidget);
    expect(find.byIcon(LucideIcons.square), findsNothing);
  });

  group('responsive actions', () {
    Widget host(SiteModel site) => ProviderScope(
      overrides: _overrides(),
      child: MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 200,
            child: SiteTable(
              sites: [site],
              selectedIds: const {},
              onEdit: (_) {},
              onToggleSelection: (_) {},
              onToggleAll: (_) {},
            ),
          ),
        ),
      ),
    );

    // A 700px window leaves ~412px for the table: narrower than the row's
    // fixed columns plus the ~220px of action buttons it used to lay out in a
    // rigid 220px box with no slack.
    testWidgets('collapses actions into one menu at a ~412px row', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(700, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      final site = SiteModel(
        id: 12,
        domain: 'myapp.test',
        rootDir: '/my/project',
        siteType: 'cli',
        command: 'npm run dev',
        port: 3000,
      );

      await tester.pumpWidget(host(site));
      await tester.pumpAndSettle();

      expect(find.byIcon(LucideIcons.moreHorizontal), findsOneWidget);
      expect(find.byIcon(LucideIcons.settings), findsNothing);

      await tester.tap(find.byIcon(LucideIcons.moreHorizontal));
      await tester.pumpAndSettle();

      expect(find.text('Logs'), findsOneWidget);
      expect(find.text('Share / Tunnel'), findsOneWidget);
      expect(find.text('Config'), findsOneWidget);
      expect(find.text('Delete'), findsOneWidget);
      expect(find.text('Start'), findsOneWidget);
    });

    testWidgets('shows every action inline at a wide row', (tester) async {
      tester.view.physicalSize = const Size(1600, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      final site = SiteModel(
        id: 12,
        domain: 'myapp.test',
        rootDir: '/my/project',
        siteType: 'cli',
        command: 'npm run dev',
        port: 3000,
      );

      await tester.pumpWidget(host(site));
      await tester.pumpAndSettle();

      expect(find.byIcon(LucideIcons.moreHorizontal), findsNothing);
      expect(find.byIcon(LucideIcons.settings), findsOneWidget);
    });
  });
}
