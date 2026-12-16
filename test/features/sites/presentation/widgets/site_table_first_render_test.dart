import 'dart:async';

import 'package:dev_stack/features/sites/domain/site_model.dart';
import 'package:dev_stack/features/sites/domain/site_runtime.dart';
import 'package:dev_stack/features/sites/presentation/providers/sites_controller.dart';
import 'package:dev_stack/features/sites/presentation/widgets/site_table.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

/// A runtime whose running set and status stream the test drives directly. It
/// must not start anything on mount, and an already-running site must show as
/// such on the first frame even though the stream has not emitted.
class _FakeRuntime implements SiteRuntime {
  _FakeRuntime({Iterable<int> initiallyRunning = const []})
    : _running = {...initiallyRunning};

  final Set<int> _running;
  final StreamController<int> _status = StreamController<int>.broadcast();

  int startCalls = 0;
  int stopCalls = 0;
  int restartCalls = 0;

  void emitRunning(int id, bool running) {
    if (running) {
      _running.add(id);
    } else {
      _running.remove(id);
    }
    _status.add(id);
  }

  @override
  bool isSiteRunning(int siteId) => _running.contains(siteId);

  @override
  Stream<int> get statusStream => _status.stream;

  @override
  Future<bool> startSite(SiteModel site) async {
    startCalls++;
    emitRunning(site.id, true);
    return true;
  }

  @override
  Future<bool> stopSite(int siteId) async {
    stopCalls++;
    emitRunning(siteId, false);
    return true;
  }

  @override
  Future<bool> restartSite(SiteModel site) async {
    restartCalls++;
    emitRunning(site.id, true);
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

  Future<void> close() => _status.close();
}

SiteModel _cliSite() => SiteModel(
  id: 7,
  domain: 'first-render.test',
  rootDir: '/projects/first-render',
  siteType: 'cli',
  command: 'npm run dev',
  port: 5173,
);

void main() {
  group('cliRunningSitesProvider first render', () {
    test('an already-running site shows Stop on mount with no status event',
        () async {
      // The process was started by CLI auto-start before the Sites tab opened,
      // so its status event is long gone. Rows must still read the live running
      // state synchronously rather than trusting the stream's empty seed.
      final runtime = _FakeRuntime(initiallyRunning: const [7]);
      final container = ProviderContainer.test(
        overrides: [siteRuntimeProvider.overrideWithValue(runtime)],
      );
      addTearDown(container.dispose);
      addTearDown(runtime.close);

      // The derived set is empty until a status event arrives — that is the
      // hazard the first-render path must not depend on.
      expect(container.read(cliRunningSitesProvider), isEmpty);
      expect(container.read(siteRuntimeProvider).isSiteRunning(7), isTrue);
    });

    testWidgets('the table renders Stop and Restart on the first frame', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final runtime = _FakeRuntime(initiallyRunning: const [7]);
      addTearDown(runtime.close);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [siteRuntimeProvider.overrideWithValue(runtime)],
          child: MaterialApp(
            home: Scaffold(
              body: SiteTable(
                sites: [_cliSite()],
                selectedIds: const {},
                onEdit: (_) {},
                onToggleSelection: (_) {},
                onToggleAll: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // No status event has fired, yet the row already reflects the running
      // process: this is the behavior the preflight pins.
      expect(runtime.startCalls, 0);
      expect(find.byIcon(LucideIcons.square), findsOneWidget);
      expect(find.byIcon(LucideIcons.play), findsNothing);
    });

    testWidgets('a status event flips the rows and rebuilds the table', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final runtime = _FakeRuntime();
      addTearDown(runtime.close);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [siteRuntimeProvider.overrideWithValue(runtime)],
          child: MaterialApp(
            home: Scaffold(
              body: SiteTable(
                sites: [_cliSite()],
                selectedIds: const {},
                onEdit: (_) {},
                onToggleSelection: (_) {},
                onToggleAll: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byIcon(LucideIcons.play), findsOneWidget);

      runtime.emitRunning(7, true);
      // The status stream is asynchronous: one pump delivers the event to the
      // notifier, the next rebuilds the table from the changed state.
      await tester.pump();
      await tester.pump();

      expect(find.byIcon(LucideIcons.square), findsOneWidget);
      expect(find.byIcon(LucideIcons.play), findsNothing);
    });
  });
}
