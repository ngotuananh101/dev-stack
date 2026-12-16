import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/apps/presentation/apps_page.dart';
import 'package:dev_stack/features/apps/presentation/widgets/category_bar.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../helpers/offline_app_ports.dart';

/// An apps list big enough that the category bar's natural width matters.
final List<AppModel> _apps = [
  for (final category in ['runtime', 'database', 'storage'])
    AppModel(
      appId: category,
      name: category,
      categories: [category],
      isInstalled: false,
      status: 'installed',
    ),
];

/// The header fixture never needs the catalog: the feed is offline and the
/// post-frame refresh swallows it, so no socket or launcher is involved.
final RecordingOfflineCatalogFeed feed = RecordingOfflineCatalogFeed();

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase.openInMemory(defaultBaseDir: '/fixture'));
  tearDown(() => db.close());

  testWidgets(
    'the marketplace header gives the category bar all the free width',
    (tester) async {
      // 840px is a window the app really allows. The header sits in AppsPage's
      // 32px padding, so the row is 776px wide.
      await tester.binding.setSurfaceSize(const Size(840, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        ProviderScope(
          overrides: offlineAppsOverrides(
            db: db,
            apps: _apps,
            feed: feed,
          ),
          child: const MaterialApp(home: Scaffold(body: AppsPage())),
        ),
      );
      await tester.pumpAndSettle();

      final categoryBar = find.byType(CategoryBar);
      final barRect = tester.getRect(categoryBar);
      // The refresh control is a 32px `AppIconButton` (size md), not the
      // 48px `IconButton` tap target, so measure it by its tooltip: it is
      // what sits against the header's right edge.
      final refreshRect = tester.getRect(find.byTooltip('Update App List'));

      // The bar must reach the refresh button, minus the 16px gap the header
      // reserves before it. A `Spacer` next to a `Flexible` splits the free
      // space in half instead, which leaves the bar floating mid-header and cuts
      // the categories at its right edge.
      expect(
        barRect.right,
        moreOrLessEquals(refreshRect.left - 16, epsilon: 0.5),
        reason:
            'the category bar must use all the width left of the refresh '
            'button, not half of it',
      );

      // Whether every pill fits is a question for the real font: the bar is a
      // horizontal scroller, and the test font's square glyphs are wider than
      // the app's, so measuring text here would not prove anything about the
      // real window.
    },
  );
}
