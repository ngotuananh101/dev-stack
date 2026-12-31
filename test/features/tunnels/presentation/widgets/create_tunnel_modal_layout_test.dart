import 'dart:async';

import 'package:dev_stack/features/tunnels/domain/tunnel_model.dart';
import 'package:dev_stack/features/tunnels/presentation/providers/tunnels_controller.dart';
import 'package:dev_stack/features/tunnels/presentation/widgets/create_tunnel_modal.dart';
import 'package:dev_stack/shared/widgets/app_button.dart';
import 'package:dev_stack/shared/widgets/app_modal_header.dart';
import 'package:dev_stack/shared/widgets/app_text_field.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Records the form's save intent and returns a distinct persisted row, so the
/// test can prove the modal pops the submitted draft and not that row.
class _RecordingSave {
  final List<TunnelModel> saved = [];
  Object? error;
  TunnelModel? persisted;

  Future<TunnelModel> call(TunnelModel tunnel) async {
    saved.add(tunnel);
    final failure = error;
    if (failure != null) throw failure;
    return persisted ?? tunnel;
  }
}

TunnelModel _draft() => TunnelModel(
  name: 'myproject.test',
  provider: 'cloudflare',
  targetType: 'site',
  targetSiteDomain: 'myproject.test',
  targetPort: 80,
);

/// Hosts the modal through showDialog so its `pop(draft)` result is observable.
class _ModalHost extends StatelessWidget {
  final TunnelModel? initial;
  final void Function(TunnelModel? result) onResult;

  const _ModalHost({required this.onResult, this.initial});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: ElevatedButton(
          onPressed: () async {
            final result = await showDialog<TunnelModel>(
              context: context,
              builder: (context) => CreateTunnelModal(initialTunnel: initial),
            );
            onResult(result);
          },
          child: const Text('Open'),
        ),
      ),
    );
  }
}

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
  });

  group('CreateTunnelModal Layout and Field Standardization', () {
    testWidgets('renders standard labels, inputs, and 36px controls', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1080, 720));
      addTearDown(() => tester.binding.setSurfaceSize(const Size(800, 600)));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            tunnelSiteDomainOptionsProvider.overrideWithValue(
              const AsyncValue.data(['mysite.test']),
            ),
          ],
          child: const MaterialApp(home: Scaffold(body: CreateTunnelModal())),
        ),
      );
      await tester.pumpAndSettle();

      // Check AppModalHeader
      expect(find.byType(AppModalHeader), findsOneWidget);
      final header = tester.widget<AppModalHeader>(find.byType(AppModalHeader));
      expect(header.title, 'Create Tunnel');

      // Check standard section labels exist
      expect(find.text('Tunnel Name'), findsOneWidget);
      expect(find.text('Target Type'), findsOneWidget);
      expect(find.text('Provider'), findsOneWidget);
      expect(find.text('Target Site'), findsOneWidget);
      expect(find.text('Auth Token (Optional)'), findsOneWidget);
      expect(find.text('Custom Domain (Optional)'), findsOneWidget);

      // Check AppTextField widgets are used
      expect(find.byType(AppTextField), findsWidgets);

      // Check Buttons
      expect(find.widgetWithText(AppButton, 'Cancel'), findsOneWidget);
      expect(find.widgetWithText(AppButton, 'Create Tunnel'), findsOneWidget);

      // Target Type toggle items (Site and Port)
      expect(find.text('Site'), findsOneWidget);
      expect(find.text('Port'), findsOneWidget);

      // Switch to Port target and verify 'Target Port' label and field appear
      await tester.tap(find.text('Port'));
      await tester.pumpAndSettle();

      expect(find.text('Target Port'), findsOneWidget);
      expect(find.text('Force HTTP/2'), findsOneWidget);
      expect(
        tester.widget<Switch>(find.byKey(const ValueKey('forceHttp2'))).value,
        isFalse,
      );
      await tester.tap(find.text('Cloudflare'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ngrok').last);
      await tester.pumpAndSettle();
      expect(find.text('Force HTTP/2'), findsNothing);
    });
  });

  group('CreateTunnelModal submission', () {
    Future<TunnelModel?> openAndSave(
      WidgetTester tester,
      _RecordingSave save, {
      TunnelModel? initial,
      Future<void> Function()? beforeSave,
    }) async {
      await tester.binding.setSurfaceSize(const Size(1080, 720));
      addTearDown(() => tester.binding.setSurfaceSize(const Size(800, 600)));

      TunnelModel? result;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            tunnelSiteDomainOptionsProvider.overrideWithValue(
              const AsyncValue.data(['mysite.test']),
            ),
            tunnelSaveProvider.overrideWithValue(save.call),
          ],
          child: MaterialApp(
            home: _ModalHost(
              initial: initial ?? (_draft()..id = 7),
              onResult: (value) => result = value,
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await beforeSave?.call();
      await tester.tap(find.text('Save Changes'));
      await tester.pumpAndSettle();
      return result;
    }

    testWidgets('saves the HTTP/2 choice independently of auto-start', (
      tester,
    ) async {
      final save = _RecordingSave();
      await openAndSave(
        tester,
        save,
        beforeSave: () async {
          final toggle = find.byKey(const ValueKey('forceHttp2'));
          await tester.ensureVisible(toggle);
          await tester.tap(toggle);
          await tester.pumpAndSettle();
        },
      );
      expect(save.saved.single.forceHttp2, isTrue);
      expect(save.saved.single.autoStart, isFalse);
    });

    testWidgets('restores HTTP/2 on edit but clears it when saving ngrok', (
      tester,
    ) async {
      final save = _RecordingSave();
      await openAndSave(
        tester,
        save,
        initial: _draft()..forceHttp2 = true,
        beforeSave: () async {
          expect(
            tester
                .widget<Switch>(find.byKey(const ValueKey('forceHttp2')))
                .value,
            isTrue,
          );
          await tester.tap(find.text('Cloudflare'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Ngrok').last);
          await tester.pumpAndSettle();
        },
      );
      expect(save.saved.single.provider, 'ngrok');
      expect(save.saved.single.forceHttp2, isFalse);
    });

    testWidgets('pops the submitted draft, not the persisted row', (
      tester,
    ) async {
      final save = _RecordingSave()
        ..persisted = TunnelModel(
          id: 42,
          name: 'myproject.test',
          provider: 'cloudflare',
          targetType: 'site',
          targetSiteDomain: 'myproject.test',
          targetPort: 80,
        );

      final result = await openAndSave(tester, save);

      // The manager saw the submitted draft, with its existing identity.
      expect(save.saved.single.id, 7);
      expect(save.saved.single.targetSiteDomain, 'myproject.test');

      // The form retires with the draft it built, not the stored row.
      expect(result?.id, 7);
      expect(result?.targetSiteDomain, 'myproject.test');
      expect(find.text('Save Changes'), findsNothing);
    });

    testWidgets('a save throw leaves the form open with its draft', (
      tester,
    ) async {
      final failure = StateError('store unavailable');
      final save = _RecordingSave()..error = failure;

      final errors = <Object>[];
      TunnelModel? result;
      var popped = false;
      await tester.binding.setSurfaceSize(const Size(1080, 720));
      addTearDown(() => tester.binding.setSurfaceSize(const Size(800, 600)));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            tunnelSiteDomainOptionsProvider.overrideWithValue(
              const AsyncValue.data(['mysite.test']),
            ),
            tunnelSaveProvider.overrideWithValue(save.call),
          ],
          child: MaterialApp(
            home: _ModalHost(
              initial: _draft()..id = 7,
              onResult: (value) {
                popped = true;
                result = value;
              },
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await runZonedGuarded(() async {
        await tester.tap(find.text('Save Changes'));
        await tester.pumpAndSettle();
        await tester.idle();
      }, (error, stack) => errors.add(error));

      expect(errors, [same(failure)]);
      expect(popped, isFalse);
      expect(result, isNull);
      expect(find.text('Save Changes'), findsOneWidget);
    });
  });
}
