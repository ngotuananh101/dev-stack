import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:dev_stack/features/tunnels/presentation/tunnels_page.dart';
import 'package:dev_stack/features/tunnels/presentation/providers/tunnels_controller.dart';
import 'package:dev_stack/features/tunnels/domain/tunnel_model.dart';
import 'package:dev_stack/features/tunnels/domain/tunnel_session.dart';
import 'package:dev_stack/app/providers/tunnels_bindings.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/core/database/app_database_provider.dart';
import 'package:dev_stack/features/tunnels/application/tunnel_process.dart';
import 'package:dev_stack/features/tunnels/data/sqlite_tunnels_store.dart';
import 'package:toastification/toastification.dart';
import 'package:dev_stack/shared/widgets/app_button.dart';

import '../support/tunnel_fakes.dart';

void main() {
  testWidgets('TunnelsPage renders header and empty state', (tester) async {
    // The header now holds three buttons; at the default 800px surface
    // the title column is squeezed to ~95px and its description wraps to
    // several lines, which grows the row and moves the buttons down. The
    // app opens at 1024px, so the same-row assertion is checked at a
    // realistic desktop width instead.
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _pumpTunnelsPage(tester);
    expect(find.text('Tunnels'), findsOneWidget);
    expect(find.text('New Tunnel'), findsOneWidget);
    expect(find.text('No tunnels configured yet'), findsOneWidget);

    // New Tunnel button is placed on the right side on the same row with the title
    final tunnelsPos = tester.getTopLeft(find.text('Tunnels'));
    final newTunnelPos = tester.getTopLeft(
      find.widgetWithText(AppButton, 'New Tunnel'),
    );
    expect(newTunnelPos.dx, greaterThan(500.0));
    expect(newTunnelPos.dx, greaterThan(tunnelsPos.dx));
    expect((newTunnelPos.dy - tunnelsPos.dy).abs(), lessThan(35.0));
  });

  testWidgets('TunnelsPage displays tunnel card with actions', (tester) async {
    final mockTunnel = TunnelModel(
      id: 10,
      name: 'Shopify Webhook',
      provider: 'cloudflare',
      targetPort: 80,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ..._testScope(tunnelsStream: Stream.value([mockTunnel])).overrides,
          tunnelSessionsProvider.overrideWith(
            () => TunnelSessionsNotifierMock({
              10: const TunnelSession(
                tunnelId: 10,
                status: TunnelStatus.running,
                publicUrl: 'https://myshop.trycloudflare.com',
              ),
            }),
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: TunnelsPage())),
      ),
    );

    await tester.pumpAndSettle();
    expect(find.text('Shopify Webhook'), findsOneWidget);
    expect(find.text('https://myshop.trycloudflare.com'), findsOneWidget);
  });

  testWidgets('Update cloudflared button downloads the latest binary', (
    tester,
  ) async {
    final binaries = _RecordingBinaries();
    await _pumpTunnelsPage(tester, binaries: binaries);

    // Both Update buttons sit in the header, left of New Tunnel.
    final cloudflaredPos = tester.getTopLeft(
      find.widgetWithText(AppButton, 'Update cloudflared'),
    );
    final ngrokPos = tester.getTopLeft(
      find.widgetWithText(AppButton, 'Update ngrok'),
    );
    final newTunnelPos = tester.getTopLeft(
      find.widgetWithText(AppButton, 'New Tunnel'),
    );
    expect(cloudflaredPos.dx, lessThan(ngrokPos.dx));
    expect(ngrokPos.dx, lessThan(newTunnelPos.dx));

    await tester.tap(find.widgetWithText(AppButton, 'Update cloudflared'));
    await settleToast(tester);

    expect(binaries.downloadedProviders, ['cloudflare']);
    expect(
      find.text('cloudflared updated to the latest version'),
      findsOneWidget,
    );

    await drainToastTimers(tester);
  });

  testWidgets('Update does not download while a Cloudflare tunnel is running', (
    tester,
  ) async {
    final binaries = _RecordingBinaries();
    final tunnel = TunnelModel(
      name: 'Shop',
      provider: 'cloudflare',
      targetPort: 80,
    );
    final scope = _testScope(tunnels: [tunnel], binaries: binaries);
    await scope.start(tunnel, TunnelStatus.running);
    await _pumpTunnelsPage(tester, scope: scope);

    await tester.tap(find.widgetWithText(AppButton, 'Update cloudflared'));
    await settleToast(tester);

    expect(binaries.downloadedProviders, isEmpty);
    expect(
      find.text('Stop the running Cloudflare tunnel first, then update.'),
      findsOneWidget,
    );

    await drainToastTimers(tester);

    // A running Cloudflare tunnel does not block the ngrok update.
    await tester.tap(find.widgetWithText(AppButton, 'Update ngrok'));
    await settleToast(tester);

    expect(binaries.downloadedProviders, ['ngrok']);
    expect(find.text('ngrok updated to the latest version'), findsOneWidget);

    await drainToastTimers(tester);
  });

  testWidgets(
    'Update does not download while a Cloudflare tunnel is downloading its binary',
    (tester) async {
      final binaries = _RecordingBinaries();
      final tunnel = TunnelModel(
        name: 'Shop',
        provider: 'cloudflare',
        targetPort: 80,
      );
      final ready = Completer<bool>();
      addTearDown(() => ready.complete(true));
      binaries.readiness = ready.future;
      final scope = _testScope(tunnels: [tunnel], binaries: binaries);
      await scope.start(tunnel, TunnelStatus.downloadingBinary);
      await _pumpTunnelsPage(tester, scope: scope);

      await tester.tap(find.widgetWithText(AppButton, 'Update cloudflared'));
      await settleToast(tester);

      expect(binaries.downloadedProviders, isEmpty);
      expect(
        find.text('Stop the running Cloudflare tunnel first, then update.'),
        findsOneWidget,
      );

      await drainToastTimers(tester);
    },
  );

  testWidgets(
    'Update does not download while a Cloudflare tunnel is connecting',
    (tester) async {
      final binaries = _RecordingBinaries();
      final tunnel = TunnelModel(
        name: 'Shop',
        provider: 'cloudflare',
        targetPort: 80,
      );
      final scope = _testScope(tunnels: [tunnel], binaries: binaries);
      await scope.start(tunnel, TunnelStatus.connecting);
      await _pumpTunnelsPage(tester, scope: scope);

      await tester.tap(find.widgetWithText(AppButton, 'Update cloudflared'));
      await settleToast(tester);

      expect(binaries.downloadedProviders, isEmpty);
      expect(
        find.text('Stop the running Cloudflare tunnel first, then update.'),
        findsOneWidget,
      );

      await drainToastTimers(tester);
    },
  );

  testWidgets('Update shows an error dialog when the download fails', (
    tester,
  ) async {
    final binaries = _RecordingBinaries(shouldThrow: true);
    await _pumpTunnelsPage(tester, binaries: binaries);

    await tester.tap(find.widgetWithText(AppButton, 'Update cloudflared'));
    await settleDialog(tester);

    expect(find.text('Could not update cloudflared'), findsOneWidget);
    expect(find.textContaining('network down'), findsOneWidget);
    expect(find.text('CLOSE'), findsOneWidget);
    await tester.tap(find.text('CLOSE'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    expect(
      find.widgetWithText(AppButton, 'Update cloudflared'),
      findsOneWidget,
    );
  });

  testWidgets('Update works while the tunnel list is still loading', (
    tester,
  ) async {
    final binaries = _RecordingBinaries();
    final rows = StreamController<List<TunnelModel>>.broadcast();
    addTearDown(rows.close);
    await _pumpTunnelsPage(
      tester,
      tunnelsStream: rows.stream,
      binaries: binaries,
      settle: false,
    );

    expect(
      find.widgetWithText(AppButton, 'Update cloudflared'),
      findsOneWidget,
    );

    await tester.tap(find.widgetWithText(AppButton, 'Update cloudflared'));
    await settleToast(tester);

    expect(binaries.downloadedProviders, ['cloudflare']);
    expect(
      find.text('cloudflared updated to the latest version'),
      findsOneWidget,
    );

    await drainToastTimers(tester);
  });

  testWidgets('Update ngrok button downloads the latest binary', (
    tester,
  ) async {
    final binaries = _RecordingBinaries();
    await _pumpTunnelsPage(tester, binaries: binaries);

    await tester.tap(find.widgetWithText(AppButton, 'Update ngrok'));
    await settleToast(tester);

    expect(binaries.downloadedProviders, ['ngrok']);
    expect(find.text('ngrok updated to the latest version'), findsOneWidget);

    await drainToastTimers(tester);
  });

  testWidgets(
    'Update ngrok does not download while an ngrok tunnel is running',
    (tester) async {
      final binaries = _RecordingBinaries();
      final tunnel = TunnelModel(
        name: 'API',
        provider: 'ngrok',
        targetPort: 3000,
      );
      final scope = _testScope(tunnels: [tunnel], binaries: binaries);
      await scope.start(tunnel, TunnelStatus.running);
      await _pumpTunnelsPage(tester, scope: scope);

      await tester.tap(find.widgetWithText(AppButton, 'Update ngrok'));
      await settleToast(tester);

      expect(binaries.downloadedProviders, isEmpty);
      expect(
        find.text('Stop the running ngrok tunnel first, then update.'),
        findsOneWidget,
      );

      await drainToastTimers(tester);

      // A running ngrok tunnel does not block the cloudflared update.
      await tester.tap(find.widgetWithText(AppButton, 'Update cloudflared'));
      await settleToast(tester);

      expect(binaries.downloadedProviders, ['cloudflare']);
      expect(
        find.text('cloudflared updated to the latest version'),
        findsOneWidget,
      );

      await drainToastTimers(tester);
    },
  );

  testWidgets('Update ngrok shows an error dialog when the download fails', (
    tester,
  ) async {
    final binaries = _RecordingBinaries(shouldThrow: true);
    await _pumpTunnelsPage(tester, binaries: binaries);

    await tester.tap(find.widgetWithText(AppButton, 'Update ngrok'));
    await settleDialog(tester);

    expect(find.text('Could not update ngrok'), findsOneWidget);
    expect(find.textContaining('network down'), findsOneWidget);
    expect(find.text('CLOSE'), findsOneWidget);
    await tester.tap(find.text('CLOSE'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.widgetWithText(AppButton, 'Update ngrok'), findsOneWidget);
  });

  testWidgets('provider busy follows the active launch while the list reloads', (
    tester,
  ) async {
    final rows = StreamController<List<TunnelModel>>.broadcast();
    addTearDown(rows.close);
    final tunnel = TunnelModel(name: 'Shop', provider: 'cloudflare');
    final scope = _testScope(tunnels: [tunnel], tunnelsStream: rows.stream);
    await scope.start(tunnel, TunnelStatus.running);
    // A saved edit and the list stream are independent of the running process.
    final edited = TunnelModel(
      id: tunnel.id,
      name: tunnel.name,
      provider: 'ngrok',
    );
    SqliteTunnelsStore(scope.db).save(edited);
    await _pumpTunnelsPage(tester, scope: scope, settle: false);
    final cloudflare = find.widgetWithText(AppButton, 'Update cloudflared');
    await tester.tap(cloudflare);
    await settleToast(tester);
    expect(scope.binaries.downloadedProviders, isEmpty);
    await drainToastTimers(tester);

    rows.add([edited]);
    await tester.pumpAndSettle();
    await tester.tap(cloudflare);
    await settleToast(tester);
    expect(scope.binaries.downloadedProviders, isEmpty);
    expect(
      find.text('Stop the running Cloudflare tunnel first, then update.'),
      findsOneWidget,
    );
    await drainToastTimers(tester);
  });

  testWidgets('failed update clears progress after page disposal', (
    tester,
  ) async {
    final gate = Completer<void>();
    final binaries = _RecordingBinaries(shouldThrow: true)
      ..downloadGate = gate.future;
    final scope = _testScope(binaries: binaries);
    final button = find.byWidgetPredicate(
      (widget) => widget is AppButton && widget.label == 'Update cloudflared',
    );
    await _pumpTunnelsPage(tester, scope: scope);
    await tester.tap(button);
    await tester.pump();
    expect(tester.widget<AppButton>(button).isLoading, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    // A new page sees the same in-flight update, even before the old call fails.
    await _pumpTunnelsPage(tester, scope: scope, settle: false);
    final showedPendingUpdate = tester.widget<AppButton>(button).isLoading;
    gate.complete();
    await tester.pumpAndSettle();
    expect(showedPendingUpdate, isTrue);
    expect(tester.widget<AppButton>(button).isLoading, isFalse);
    expect(find.text('Could not update cloudflared'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Update buttons sit below the title on a narrow window', (
    tester,
  ) async {
    // 720px surface: pumpTunnelsPage pumps without a sidebar, so the
    // content is 672px wide (720 minus 24px page padding on each side),
    // below the 768px stacking threshold.
    tester.view.physicalSize = const Size(720, 520);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _pumpTunnelsPage(tester);

    final buttonTop = tester
        .getTopLeft(find.widgetWithText(AppButton, 'Update cloudflared'))
        .dy;
    final descriptionBottom = tester
        .getBottomLeft(
          find.text('Expose local sites and ports to the public internet'),
        )
        .dy;
    expect(buttonTop, greaterThan(descriptionBottom));
  });

  testWidgets('Update buttons sit on the same row as the title at 1024px', (
    tester,
  ) async {
    // 1024px surface: content is 976px wide, above the 768px stacking
    // threshold, so the buttons share the title's row.
    tester.view.physicalSize = const Size(1024, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _pumpTunnelsPage(tester);

    final buttonTop = tester
        .getTopLeft(find.widgetWithText(AppButton, 'Update cloudflared'))
        .dy;
    final descriptionBottom = tester
        .getBottomLeft(
          find.text('Expose local sites and ports to the public internet'),
        )
        .dy;
    expect(buttonTop, lessThan(descriptionBottom));
  });
}

// This render-only test does not need a running process.
class TunnelSessionsNotifierMock extends TunnelSessionsNotifier {
  TunnelSessionsNotifierMock(this._initial);

  final Map<int, TunnelSession> _initial;

  @override
  Map<int, TunnelSession> build() => _initial;
}

class _RecordingBinaries extends ReadyTunnelBinaries {
  _RecordingBinaries({this.shouldThrow = false});

  final bool shouldThrow;
  final List<String> downloadedProviders = [];
  Future<bool> readiness = Future.value(true);
  Future<void>? downloadGate;

  @override
  Future<bool> isBinaryDownloaded(String provider) => readiness;

  @override
  Future<void> downloadBinary(
    String provider, {
    void Function(double progress)? onProgress,
    TunnelCancellation? cancellation,
  }) async {
    downloadedProviders.add(provider);
    await downloadGate;
    if (shouldThrow) throw Exception('network down');
  }
}

_TestScope _testScope({
  List<TunnelModel> tunnels = const [],
  _RecordingBinaries? binaries,
  Stream<List<TunnelModel>>? tunnelsStream,
}) => _TestScope(tunnels, binaries ?? _RecordingBinaries(), tunnelsStream);

class _TestScope {
  _TestScope(this.tunnels, this.binaries, this.tunnelsStream) {
    for (final tunnel in tunnels) {
      tunnel.id = SqliteTunnelsStore(db).save(tunnel).id;
    }
    addTearDown(db.close);
    addTearDown(() => child.finish(0));
  }

  final List<TunnelModel> tunnels;
  final _RecordingBinaries binaries;
  final Stream<List<TunnelModel>>? tunnelsStream;
  final db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
  final child = FakeTunnelProcess(1234);
  late final ProviderContainer scope = ProviderContainer.test(
    overrides: overrides,
  );

  List<Override> get overrides => [
    appDatabaseProvider.overrideWithValue(db),
    ...tunnelsOverrides(binaries: binaries, spawn: (_, _) async => child),
    if (tunnelsStream != null)
      tunnelsStreamProvider.overrideWith((ref) => tunnelsStream!),
  ];

  Future<void> start(TunnelModel tunnel, TunnelStatus status) async {
    final downloading = Completer<void>();
    final sub = scope.listen(tunnelSessionsProvider, (_, sessions) {
      if (sessions[tunnel.id]?.status == TunnelStatus.downloadingBinary &&
          !downloading.isCompleted) {
        downloading.complete();
      }
    });
    final start = scope.read(tunnelSessionsProvider.notifier).start(tunnel);
    if (status == TunnelStatus.downloadingBinary) {
      await downloading.future;
    } else {
      await start;
    }
    sub.close();
    if (status == TunnelStatus.running) {
      final ready = Completer<void>();
      final sub = scope.listen(tunnelSessionsProvider, (_, sessions) {
        if (sessions[tunnel.id]?.status == TunnelStatus.running &&
            !ready.isCompleted) {
          ready.complete();
        }
      });
      child.emitStdout(
        utf8.encode(
          tunnel.provider == 'ngrok'
              ? 'https://fixture.ngrok.io\n'
              : 'https://fixture.trycloudflare.com\n',
        ),
      );
      await ready.future;
      sub.close();
    }
    expect(scope.read(tunnelSessionsProvider)[tunnel.id]?.status, status);
  }
}

/// Pumps [TunnelsPage] with the same scope used to start tunnels before mount.
Future<void> _pumpTunnelsPage(
  WidgetTester tester, {
  _TestScope? scope,
  _RecordingBinaries? binaries,
  Stream<List<TunnelModel>>? tunnelsStream,
  bool settle = true,
}) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container:
          (scope ??
                  _testScope(binaries: binaries, tunnelsStream: tunnelsStream))
              .scope,
      child: ToastificationWrapper(
        child: MaterialApp(home: const Scaffold(body: TunnelsPage())),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    // The loading spinner animates until the list or update resolves.
    await tester.pump();
  }
}

/// Lets a toast's enqueue/entry animation finish after a tap.
///
/// The toast is inserted from a post-frame callback, so it needs a frame
/// after the tap before it exists, then a few hundred milliseconds for its
/// entry animation to reach full size.
Future<void> settleToast(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(milliseconds: 700));
}

/// Lets an app alert finish its entry animation after a tap.
///
/// Do not use pumpAndSettle here: while the dialog is open the Update
/// button is still spinning (the handler awaits the dialog's dismissal),
/// and the spinner animates forever.
Future<void> settleDialog(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(milliseconds: 700));
}

/// Runs past the toast's own auto-close timer so no pending timer outlives
/// the test.
Future<void> drainToastTimers(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 4));
  await tester.pump(const Duration(milliseconds: 700));
}
