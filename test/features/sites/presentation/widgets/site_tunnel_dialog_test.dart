import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:dev_stack/features/sites/domain/site_model.dart';
import 'package:dev_stack/features/sites/presentation/providers/sites_controller.dart';
import 'package:dev_stack/features/sites/presentation/widgets/site_tunnel_dialog.dart';
import 'package:dev_stack/features/tunnels/domain/tunnel_model.dart';
import 'package:dev_stack/features/tunnels/domain/tunnel_session.dart';

/// Reactive state the Sites-owned tunnel sources read in the tests. A fresh
/// [ProviderScope] gives every test its own instances, so no state leaks.
class _TunnelListState extends Notifier<AsyncValue<List<TunnelModel>>> {
  @override
  AsyncValue<List<TunnelModel>> build() => const AsyncValue.data([]);

  void set(AsyncValue<List<TunnelModel>> value) => state = value;
}

final _tunnelListStateProvider =
    NotifierProvider<_TunnelListState, AsyncValue<List<TunnelModel>>>(
      _TunnelListState.new,
    );

class _TunnelSessionsState extends Notifier<Map<int, TunnelSession>> {
  @override
  Map<int, TunnelSession> build() => const {};

  void set(Map<int, TunnelSession> value) => state = value;
}

final _tunnelSessionsStateProvider =
    NotifierProvider<_TunnelSessionsState, Map<int, TunnelSession>>(
      _TunnelSessionsState.new,
    );

/// Records every intent the dialog sends and the exact order it sends them.
///
/// [save] returns an independent persisted row whose id differs from the
/// draft, so a test can tell which model reached `start`.
class _RecordingTunnelActions implements SiteTunnelActions {
  final List<String> calls = [];
  final List<TunnelModel> saved = [];
  final List<TunnelModel> started = [];
  final List<int> stopped = [];
  final List<int> cancelled = [];

  Object? saveError;
  Object? startError;
  TunnelModel? persisted;

  @override
  Future<TunnelModel> save(TunnelModel tunnel) async {
    calls.add('save');
    saved.add(tunnel);
    final error = saveError;
    if (error != null) throw error;
    return persisted ??
        TunnelModel(
          id: 42,
          name: tunnel.name,
          provider: tunnel.provider,
          targetType: tunnel.targetType,
          targetSiteDomain: tunnel.targetSiteDomain,
          targetPort: tunnel.targetPort,
        );
  }

  @override
  void refresh() => calls.add('refresh');

  @override
  Future<void> start(TunnelModel tunnel) async {
    calls.add('start');
    started.add(tunnel);
    final error = startError;
    if (error != null) throw error;
  }

  @override
  Future<void> stop(int tunnelId) async {
    calls.add('stop');
    stopped.add(tunnelId);
  }

  @override
  Future<void> cancelStart(int tunnelId) async {
    calls.add('cancelStart');
    cancelled.add(tunnelId);
  }
}

/// A minimal host screen that shows SiteTunnelDialog via showDialog, so that
/// Navigator.pop inside the dialog works correctly during tests.
class _HostScreen extends ConsumerWidget {
  final SiteModel site;

  const _HostScreen({required this.site});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      body: Center(
        child: ElevatedButton(
          onPressed: () {
            showDialog(
              context: context,
              builder: (context) => SiteTunnelDialog(site: site),
            );
          },
          child: const Text('Open Dialog'),
        ),
      ),
    );
  }
}

Future<void> _openDialog(WidgetTester tester) async {
  await tester.tap(find.text('Open Dialog'));
  await tester.pumpAndSettle();
}

SiteModel _site() => SiteModel(
  id: 1,
  domain: 'myproject.test',
  rootDir: '/var/www/myproject',
  phpPort: 9000,
);

TunnelModel _tunnel({int id = 10, int targetPort = 9000}) => TunnelModel(
  id: id,
  name: 'myproject.test',
  provider: 'cloudflare',
  targetType: 'site',
  targetSiteDomain: 'myproject.test',
  targetPort: targetPort,
);

/// Pumps the host with fixed tunnel state and recording actions.
Future<ProviderContainer> _pump(
  WidgetTester tester, {
  required _RecordingTunnelActions actions,
  List<TunnelModel> tunnels = const [],
  Map<int, TunnelSession> sessions = const {},
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        siteTunnelActionsProvider.overrideWithValue(actions),
        siteTunnelListProvider.overrideWithValue(AsyncValue.data(tunnels)),
        siteTunnelSessionsProvider.overrideWithValue(sessions),
      ],
      child: MaterialApp(home: _HostScreen(site: _site())),
    ),
  );
  await _openDialog(tester);
  return ProviderScope.containerOf(tester.element(find.text('Share myproject.test')));
}

void main() {
  testWidgets(
    'shows quick tunnel options when no tunnel configured',
    (tester) async {
      await _pump(tester, actions: _RecordingTunnelActions());

      expect(find.text('Share myproject.test'), findsOneWidget);
      expect(find.text('Start Quick Tunnel (Cloudflare)'), findsOneWidget);
      expect(find.text('Configure Tunnel'), findsOneWidget);
    },
  );

  testWidgets(
    'quick tunnel saves, refreshes, then starts the persisted row and closes',
    (tester) async {
      final actions = _RecordingTunnelActions();
      await _pump(tester, actions: actions);

      await tester.tap(find.text('Start Quick Tunnel (Cloudflare)'));
      await tester.pumpAndSettle();

      // Save → refresh → start, in that exact order, with the manager's row.
      expect(actions.calls, ['save', 'refresh', 'start']);
      expect(actions.started.single.id, 42);
      expect(identical(actions.started.single, actions.saved.single), isFalse);

      // Cloudflare, site target, the site domain and HTTP port 80 (not the
      // cached PHP FastCGI port 9000).
      final draft = actions.saved.single;
      expect(draft.provider, 'cloudflare');
      expect(draft.targetType, 'site');
      expect(draft.targetSiteDomain, 'myproject.test');
      expect(draft.targetPort, 80);

      expect(find.text('Start Quick Tunnel (Cloudflare)'), findsNothing);
    },
  );

  testWidgets(
    'a save throw aborts before refresh/start and keeps the dialog open',
    (tester) async {
      final failure = StateError('store unavailable');
      final actions = _RecordingTunnelActions()..saveError = failure;
      await _pump(tester, actions: actions);

      // The async callback's error escapes unchanged; observe the zone boundary
      // so the exact identity is asserted rather than a framework wrapper.
      final errors = <Object>[];
      await runZonedGuarded(() async {
        await tester.tap(find.text('Start Quick Tunnel (Cloudflare)'));
        await tester.pumpAndSettle();
        await tester.idle();
      }, (error, stack) => errors.add(error));

      expect(errors, [same(failure)]);
      expect(actions.calls, ['save']);
      expect(find.text('Start Quick Tunnel (Cloudflare)'), findsOneWidget);
    },
  );

  testWidgets(
    'a start throw does not close the dialog and can still be retried',
    (tester) async {
      final failure = ArgumentError('unsupported driver');
      final actions = _RecordingTunnelActions()..startError = failure;
      await _pump(tester, actions: actions);

      final errors = <Object>[];
      await runZonedGuarded(() async {
        await tester.tap(find.text('Start Quick Tunnel (Cloudflare)'));
        await tester.pumpAndSettle();
        await tester.idle();
      }, (error, stack) => errors.add(error));

      // Save and refresh did happen; only the close callback is skipped.
      expect(errors, [same(failure)]);
      expect(actions.calls, ['save', 'refresh', 'start']);
      expect(find.text('Start Quick Tunnel (Cloudflare)'), findsOneWidget);
    },
  );

  testWidgets(
    'a normally returned start closes even when the session reports error',
    (tester) async {
      final actions = _RecordingTunnelActions();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            siteTunnelActionsProvider.overrideWithValue(actions),
            siteTunnelListProvider.overrideWith((ref) {
              return ref.watch(_tunnelListStateProvider);
            }),
            siteTunnelSessionsProvider.overrideWith((ref) {
              return ref.watch(_tunnelSessionsStateProvider);
            }),
          ],
          child: MaterialApp(home: _HostScreen(site: _site())),
        ),
      );
      await _openDialog(tester);

      final container = ProviderScope.containerOf(
        tester.element(find.text('Share myproject.test')),
      );

      // The manager reports the failure through the session projection and
      // still returns normally; the dialog closes because the future completed,
      // not because the tunnel is running.
      actions.persisted = null;
      await tester.tap(find.text('Start Quick Tunnel (Cloudflare)'));
      container.read(_tunnelSessionsStateProvider.notifier).set({
        42: const TunnelSession(
          tunnelId: 42,
          status: TunnelStatus.error,
          errorMessage: 'binary download failed',
        ),
      });
      await tester.pumpAndSettle();

      expect(actions.calls, ['save', 'refresh', 'start']);
      expect(find.text('Start Quick Tunnel (Cloudflare)'), findsNothing);
    },
  );

  testWidgets(
    'reactive tunnel list and session projection update the dialog',
    (tester) async {
      final actions = _RecordingTunnelActions();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            siteTunnelActionsProvider.overrideWithValue(actions),
            siteTunnelListProvider.overrideWith((ref) {
              return ref.watch(_tunnelListStateProvider);
            }),
            siteTunnelSessionsProvider.overrideWith((ref) {
              return ref.watch(_tunnelSessionsStateProvider);
            }),
          ],
          child: MaterialApp(home: _HostScreen(site: _site())),
        ),
      );
      await _openDialog(tester);

      final container = ProviderScope.containerOf(
        tester.element(find.text('Share myproject.test')),
      );

      expect(find.text('Start Quick Tunnel (Cloudflare)'), findsOneWidget);

      container.read(_tunnelListStateProvider.notifier).set(
        AsyncValue.data([_tunnel()]),
      );
      container.read(_tunnelSessionsStateProvider.notifier).set({
        10: const TunnelSession(
          tunnelId: 10,
          status: TunnelStatus.running,
          publicUrl: 'https://myproject.trycloudflare.com',
        ),
      });
      await tester.pumpAndSettle();

      expect(find.text('RUNNING'), findsOneWidget);
      expect(find.text('https://myproject.trycloudflare.com'), findsOneWidget);
      expect(find.text('Start Quick Tunnel (Cloudflare)'), findsNothing);

      // A reported error replaces the running state through the same view.
      container.read(_tunnelSessionsStateProvider.notifier).set({
        10: const TunnelSession(
          tunnelId: 10,
          status: TunnelStatus.error,
          errorMessage: 'binary download failed',
        ),
      });
      await tester.pumpAndSettle();

      expect(find.text('ERROR'), findsOneWidget);
      expect(find.text('Error: binary download failed'), findsOneWidget);
      expect(find.text('Start Tunnel'), findsOneWidget);
    },
  );

  testWidgets('shows a running token tunnel without a known URL as connected', (
    tester,
  ) async {
    final tunnel = TunnelModel(
      id: 10,
      name: 'myproject.test',
      provider: 'cloudflare',
      targetType: 'site',
      targetSiteDomain: 'myproject.test',
      authToken: 'cf_token_12345',
    );

    await _pump(
      tester,
      actions: _RecordingTunnelActions(),
      tunnels: [tunnel],
      sessions: {
        10: const TunnelSession(tunnelId: 10, status: TunnelStatus.running),
      },
    );

    expect(find.text('RUNNING'), findsOneWidget);
    expect(find.text('Not running'), findsNothing);
    expect(
      find.text('Connected (route set in provider dashboard)'),
      findsOneWidget,
    );
    expect(find.text('Stop'), findsOneWidget);
  });

  testWidgets('start, stop and cancel stay distinct intents', (tester) async {
    final actions = _RecordingTunnelActions();

    // Stopped: Start calls start with the configured tunnel.
    await _pump(
      tester,
      actions: actions,
      tunnels: [_tunnel()],
      sessions: {10: const TunnelSession(tunnelId: 10, status: TunnelStatus.stopped)},
    );
    expect(find.text('Start Tunnel'), findsOneWidget);
    await tester.tap(find.text('Start Tunnel'));
    await tester.pumpAndSettle();
    expect(actions.calls, ['start']);
    expect(actions.started.single.id, 10);
    expect(actions.stopped, isEmpty);
    expect(actions.cancelled, isEmpty);
  });

  testWidgets('stop sends a stop, not a start or cancel', (tester) async {
    final actions = _RecordingTunnelActions();
    await _pump(
      tester,
      actions: actions,
      tunnels: [_tunnel()],
      sessions: {
        10: const TunnelSession(
          tunnelId: 10,
          status: TunnelStatus.running,
          publicUrl: 'https://myproject.trycloudflare.com',
        ),
      },
    );

    expect(find.text('Stop'), findsOneWidget);
    await tester.tap(find.text('Stop'));
    await tester.pumpAndSettle();

    expect(actions.calls, ['stop']);
    expect(actions.stopped, [10]);
    expect(actions.started, isEmpty);
    expect(actions.cancelled, isEmpty);
  });

  testWidgets('cancel sends a cancelStart, not a stop or start', (
    tester,
  ) async {
    final actions = _RecordingTunnelActions();
    await _pump(
      tester,
      actions: actions,
      tunnels: [_tunnel()],
      sessions: {
        10: const TunnelSession(
          tunnelId: 10,
          status: TunnelStatus.downloadingBinary,
        ),
      },
    );

    expect(find.text('Cancel'), findsOneWidget);
    expect(find.text('Stop'), findsNothing);
    expect(find.text('Start Tunnel'), findsNothing);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(actions.calls, ['cancelStart']);
    expect(actions.cancelled, [10]);
    expect(actions.stopped, isEmpty);
    expect(actions.started, isEmpty);
  });
}
