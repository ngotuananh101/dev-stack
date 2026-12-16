import 'package:dev_stack/core/theme/app_colors.dart';
import 'package:dev_stack/features/sites/domain/site_model.dart';
import 'package:dev_stack/features/sites/presentation/providers/sites_controller.dart';
import 'package:dev_stack/features/sites/presentation/sites_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../helpers/site_runtime_fixture.dart';

/// Serves an empty list without composition's store, so the page renders its
/// toolbar and empty state.
class _StaticSitesController extends SitesController {
  @override
  Future<List<SiteModel>> build() async => [];
}

void main() {
  testWidgets('sites toolbar wraps its buttons and shrinks the search field', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(520, 720));
    addTearDown(() => tester.binding.setSurfaceSize(const Size(800, 600)));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sitesProvider.overrideWith(_StaticSitesController.new),
          ...siteRuntimeOverrides(),
        ],
        child: const MaterialApp(home: Scaffold(body: SitesPage())),
      ),
    );
    await tester.pumpAndSettle();

    // No RenderFlex overflow reaching this point is the proof the toolbar fits
    // a narrow window instead of pushing its search field out of reach.
    expect(tester.takeException(), isNull);

    final searchField = tester.widget<TextField>(find.byType(TextField).first);
    expect(searchField.decoration?.hintStyle?.color, const Color(0x59FFFFFF));
    expect(searchField.style?.color, AppColors.textPrimary);
    expect(
      (searchField.decoration?.prefixIcon as Icon).color,
      AppColors.textMuted,
    );

    final searchWidth = tester.getSize(find.byType(TextField).first).width;
    expect(searchWidth, lessThan(280));
    expect(find.text('Add Site'), findsOneWidget);
  });
}
