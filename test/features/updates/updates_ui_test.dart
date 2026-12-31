import 'dart:async';

import 'package:dev_stack/app/providers/updates_bindings.dart';
import 'package:dev_stack/features/updates/domain/release.dart';
import 'package:dev_stack/features/updates/presentation/providers/updates_controller.dart';
import 'package:dev_stack/features/updates/presentation/widgets/updates_modal.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fixture.dart';

void main() {
  final newer = Release.parse(fixture());
  test(
    'startup is lazy, shared with a manual check and only notifies once',
    () async {
      var reads = 0;
      final pending = Completer<Release>();
      final container = ProviderContainer.test(
        overrides: updatesOverrides(
          '1.4.1',
          platform: 'linux',
          read: () {
            reads++;
            return pending.future;
          },
        ),
      );
      final controller = container.read(updatesControllerProvider.notifier);
      expect(reads, 0);
      final first = controller.checkAtStartup();
      expect(await controller.checkAtStartup(), isNull);
      expect(reads, 1);
      pending.complete(newer);
      expect(await first, '1.4.2');
      expect(await controller.checkAtStartup(), isNull);
      expect(reads, 1);
    },
  );
  test(
    'startup stays silent for current, offline or unverified releases',
    () async {
      for (final read in <Future<Release> Function()>[
        () async => newer,
        () async => throw Exception('offline'),
        () async => throw const InvalidSignature(),
      ]) {
        final container = ProviderContainer.test(
          overrides: updatesOverrides('1.4.2', platform: 'windows', read: read),
        );
        expect(
          await container
              .read(updatesControllerProvider.notifier)
              .checkAtStartup(),
          isNull,
        );
      }
    },
  );
  testWidgets(
    'manual check joins startup, opens only a verified release and clears stale actions on retry',
    (tester) async {
      final reads = <Completer<Release>>[];
      final opened = <Release>[];
      final container = ProviderContainer.test(
        overrides: updatesOverrides(
          '1.4.1',
          platform: 'linux',
          read: () {
            reads.add(Completer<Release>());
            return reads.last.future;
          },
          open: (release) async {
            opened.add(release);
            return true;
          },
        ),
      );
      final startup = container
          .read(updatesControllerProvider.notifier)
          .checkAtStartup();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: Scaffold(body: UpdatesModal())),
        ),
      );
      await tester.pump();
      expect(find.text('Checking for updates…'), findsOneWidget);
      expect(reads, hasLength(1));
      reads.single.complete(newer);
      await tester.pumpAndSettle();
      expect(await startup, isNull);
      expect(find.text('Version 1.4.2 is available'), findsOneWidget);
      expect(find.text('Test release notes.'), findsOneWidget);
      expect(find.text('dev-stack-linux-x64.AppImage'), findsOneWidget);
      expect(find.text('dev-stack-windows-x64.zip'), findsNothing);
      expect(opened, isEmpty);
      await tester.tap(find.text('View on GitHub'));
      await tester.pump();
      expect(opened, [newer]);
      await tester.tap(find.text('Check Again'));
      await tester.pump();
      expect(find.text('View on GitHub'), findsNothing);
      reads.last.completeError(const InvalidSignature());
      await tester.pumpAndSettle();
      expect(find.text('Could not verify the release.'), findsOneWidget);
      expect(find.text('View on GitHub'), findsNothing);
      await tester.tap(find.text('Check Again'));
      await tester.pump();
      reads.last.completeError(Exception('offline'));
      await tester.pumpAndSettle();
      expect(find.text('Could not reach GitHub.'), findsOneWidget);
      expect(reads, hasLength(3));
    },
  );
}
