import 'dart:io';

import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/apps/presentation/apps_page.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/offline_app_ports.dart';

/// An app the row offers to open, so the fake launcher can prove the tap
/// reached the one root Apps owner. The executor file must exist: the owner
/// checks it before asking the launcher.
AppModel _openableApp(String executablePath) => AppModel(
  appId: 'mongodb-compass',
  name: 'MongoDB Compass',
  categories: const ['tool'],
  isInstalled: true,
  status: 'installed',
  execFilePath: executablePath,
);

void main() {
  late AppDatabase db;
  late List<String> opened;
  late RecordingOfflineCatalogFeed feed;
  late Directory fixtureDir;
  late String executablePath;
  late List<Override> overrides;

  setUp(() {
    db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
    opened = [];
    feed = RecordingOfflineCatalogFeed(requestedUrls: <String>[]);
    fixtureDir = Directory.systemTemp.createTempSync('apps_mount_');
    executablePath = '${fixtureDir.path}/MongoDB Compass';
    File(executablePath).createSync();
    // Built once per test: the same override objects keep the same container,
    // and therefore the same keep-alive Apps owner, across pumpWidget calls.
    overrides = offlineAppsOverrides(
      db: db,
      apps: [_openableApp(executablePath)],
      feed: feed,
      onOpen: opened.add,
    );
  });
  tearDown(() {
    db.close();
    fixtureDir.deleteSync(recursive: true);
  });

  Widget page() =>
      ProviderScope(overrides: overrides, child: const _Host(showPage: true));

  // One scope for the whole test: only the page below it mounts and unmounts,
  // exactly like switching Marketplace tabs. Rebuilding the ProviderScope would
  // dispose the keep-alive owner and legitimately start a new one.
  Widget host() =>
      ProviderScope(overrides: overrides, child: const _Host(showPage: false));

  testWidgets(
    'the first Marketplace mount requests exactly one post-frame refresh',
    (tester) async {
      // Before the first mount there is no attempt at all.
      expect(feed.requestedUrls, isEmpty);

      // The first frame's post-frame callback is the one request.
      await tester.pumpWidget(page());
      expect(feed.requestedUrls, hasLength(1));

      // Rendering more frames never re-requests it.
      await tester.pump(const Duration(milliseconds: 100));
      expect(feed.requestedUrls, hasLength(1));

      // The offline failure is silent: no error dialog, list still rendered.
      expect(tester.takeException(), isNull);
      expect(find.text('MongoDB Compass'), findsWidgets);
    },
  );

  testWidgets('a true unmount and remount does not fetch a second time', (
    tester,
  ) async {
    await tester.pumpWidget(page());
    await tester.pump();
    expect(feed.requestedUrls, hasLength(1));

    // Unmount only the page: the scope and its keep-alive owner stay, exactly
    // like leaving the Marketplace tab and coming back.
    await tester.pumpWidget(host());
    await tester.pump();
    expect(find.byType(AppsPage), findsNothing);

    // Remount the page on the same owner.
    await tester.pumpWidget(page());
    await tester.pump();

    expect(feed.requestedUrls, hasLength(1));
  });

  testWidgets('a row action reaches the one root Apps owner', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(page());
    await tester.pump();
    await tester.pumpAndSettle();

    // The action goes through the controller and the composition adapter,
    // so it addresses the owner that exists now, not a stale handle.
    final openButton = find.byTooltip('Open Application');
    expect(openButton, findsOneWidget);
    await tester.tap(openButton);

    // The owner verifies the executable with real file I/O before it asks the
    // launcher, so let the real event loop finish that chain first.
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }

    expect(opened, [executablePath]);
  });
}

/// Keeps the ProviderScope itself mounted while the page switches on and off.
class _Host extends StatelessWidget {
  const _Host({required this.showPage});

  final bool showPage;

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Scaffold(body: showPage ? const AppsPage() : const SizedBox.shrink()),
  );
}
