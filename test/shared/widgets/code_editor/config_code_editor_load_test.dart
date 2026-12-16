import 'dart:async';

import 'package:dev_stack/shared/widgets/app_button.dart';
import 'package:dev_stack/shared/widgets/code_editor/config_code_editor.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:re_editor/re_editor.dart';

Future<void> _pumpEditor(
  WidgetTester tester, {
  required Future<CodeEditorLoadResult> Function() onLoad,
  Future<bool> Function(String content)? onSave,
  String filePath = '/virtual/hosts',
  Key? key,
}) async {
  await tester.binding.setSurfaceSize(const Size(1000, 700));
  addTearDown(() => tester.binding.setSurfaceSize(const Size(800, 600)));
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: ConfigCodeEditor(
          key: key,
          filePath: filePath,
          onLoad: onLoad,
          onSave: onSave,
        ),
      ),
    ),
  );
  await tester.pump();
}

String _editorText(WidgetTester tester) =>
    tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!.text;

void main() {
  group('ConfigCodeEditor custom load', () {
    testWidgets('loads text and byte size through the injected source', (
      tester,
    ) async {
      await _pumpEditor(
        tester,
        onLoad: () async =>
            const CodeEditorLoadResult(text: 'loaded text', byteSize: 11),
      );
      await tester.pumpAndSettle();

      expect(_editorText(tester), 'loaded text');
      expect(find.byType(CodeEditor), findsOneWidget);
    });

    testWidgets('a stale load never overwrites a newer one', (tester) async {
      final reads = <Completer<CodeEditorLoadResult>>[];
      await _pumpEditor(
        tester,
        onLoad: () {
          final completer = Completer<CodeEditorLoadResult>();
          reads.add(completer);
          return completer.future;
        },
      );

      // Change the source identity, which starts a second load.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ConfigCodeEditor(
              key: const ValueKey('edited'),
              filePath: '/virtual/hosts',
              onLoad: () {
                final completer = Completer<CodeEditorLoadResult>();
                reads.add(completer);
                return completer.future;
              },
            ),
          ),
        ),
      );
      await tester.pump();
      expect(reads, hasLength(2));

      // The newer load finishes first; the older then finishes late.
      reads[1].complete(const CodeEditorLoadResult(text: 'newer', byteSize: 5));
      await tester.pumpAndSettle();
      reads[0].complete(const CodeEditorLoadResult(text: 'older', byteSize: 5));
      await tester.pumpAndSettle();

      expect(_editorText(tester), 'newer');
    });

    testWidgets('a custom load error message is displayed', (tester) async {
      await _pumpEditor(
        tester,
        onLoad: () async =>
            throw const CodeEditorLoadException('File does not exist: /x'),
      );
      await tester.pumpAndSettle();

      expect(find.text('File does not exist: /x'), findsOneWidget);
      expect(find.byType(CodeEditor), findsNothing);
    });

    testWidgets('an unexpected custom load error keeps the generic message', (
      tester,
    ) async {
      await _pumpEditor(tester, onLoad: () async => throw StateError('boom'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Failed to load file'), findsOneWidget);
    });

    testWidgets('a failed custom load never falls back to the disk', (
      tester,
    ) async {
      // The file path exists in memory only; if the editor fell back to a disk
      // read it would show "File does not exist" for the path instead of the
      // custom message.
      await _pumpEditor(
        tester,
        filePath: '/this/path/does/not/exist',
        onLoad: () async =>
            throw const CodeEditorLoadException('custom failure'),
      );
      await tester.pumpAndSettle();

      expect(find.text('custom failure'), findsOneWidget);
      expect(find.textContaining('File does not exist: /this'), findsNothing);
    });

    testWidgets('a successful reload clears a stale load error', (
      tester,
    ) async {
      var calls = 0;
      final reloadKey = GlobalKey<ConfigCodeEditorState>();
      await _pumpEditor(
        tester,
        key: reloadKey,
        onLoad: () async {
          calls++;
          if (calls == 1) {
            throw const CodeEditorLoadException('File does not exist: /x');
          }
          return const CodeEditorLoadResult(text: 'recovered', byteSize: 9);
        },
      );
      await tester.pumpAndSettle();
      expect(find.text('File does not exist: /x'), findsOneWidget);

      // Reload stays reachable on the error frame so a standalone editor can
      // recover; the Hosts page's Ctrl+E acts on the same state entry point.
      await tester.tap(find.text('Reload'));
      await tester.pumpAndSettle();

      expect(calls, 2);
      expect(find.text('File does not exist: /x'), findsNothing);
      expect(_editorText(tester), 'recovered');
    });

    testWidgets('a stale failure cannot clear or replace a newer success', (
      tester,
    ) async {
      final reads = <Completer<CodeEditorLoadResult>>[];
      final reloadKey = GlobalKey<ConfigCodeEditorState>();
      await _pumpEditor(
        tester,
        key: reloadKey,
        onLoad: () {
          final completer = Completer<CodeEditorLoadResult>();
          reads.add(completer);
          return completer.future;
        },
      );

      // A second generation starts while the first is still pending.
      reloadKey.currentState!.reload();
      await tester.pump();
      expect(reads, hasLength(2));

      reads[1].complete(const CodeEditorLoadResult(text: 'newer', byteSize: 5));
      await tester.pumpAndSettle();
      reads[0].completeError(const CodeEditorLoadException('stale failure'));
      await tester.pumpAndSettle();

      expect(_editorText(tester), 'newer');
      expect(find.text('stale failure'), findsNothing);
      expect(find.textContaining('Failed to load file'), findsNothing);
    });

    testWidgets('a reload calls the custom source again', (tester) async {
      var calls = 0;
      await _pumpEditor(
        tester,
        onLoad: () async {
          calls++;
          return CodeEditorLoadResult(text: 'v$calls', byteSize: 2);
        },
      );
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(_editorText(tester), 'v1');

      await tester.tap(find.text('Reload'));
      await tester.pumpAndSettle();

      expect(calls, 2);
      expect(_editorText(tester), 'v2');
    });
  });

  group('ConfigCodeEditor save', () {
    testWidgets('switching files cannot save old edits into a pending target', (
      tester,
    ) async {
      final next = Completer<CodeEditorLoadResult>();
      final writes = <String>[];
      await _pumpEditor(
        tester,
        filePath: '/a',
        onLoad: () async =>
            const CodeEditorLoadResult(text: 'first', byteSize: 5),
        onSave: (_) async => true,
      );
      await tester.pumpAndSettle();
      tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!.text =
          'draft A';
      await tester.pump();
      await _pumpEditor(
        tester,
        filePath: '/b',
        onLoad: () => next.future,
        onSave: (text) async {
          writes.add(text);
          return true;
        },
      );
      final save = find.text('Save Changes');
      if (save.evaluate().isNotEmpty) await tester.tap(save);
      expect(writes, isEmpty);
      next.complete(const CodeEditorLoadResult(text: 'second', byteSize: 6));
      await tester.pumpAndSettle();
      expect(_editorText(tester), 'second');
      tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!.text =
          'draft B';
      await tester.pump();
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(writes, ['draft B']);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('a late file read cannot overwrite a new inline document', (
      tester,
    ) async {
      final first = Completer<CodeEditorLoadResult>();
      await _pumpEditor(tester, filePath: '/a', onLoad: () => first.future);
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ConfigCodeEditor(filePath: '/b', content: 'inline B'),
          ),
        ),
      );
      first.complete(const CodeEditorLoadResult(text: 'late A', byteSize: 6));
      await tester.pumpAndSettle();
      expect(_editorText(tester), 'inline B');
    });

    testWidgets('a denied save keeps the edit dirty', (tester) async {
      await _pumpEditor(
        tester,
        onLoad: () async =>
            const CodeEditorLoadResult(text: 'original', byteSize: 8),
        onSave: (_) async => false,
      );
      await tester.pumpAndSettle();

      tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!.text =
          'edited';
      await tester.pump();

      await tester.tap(find.text('Save Changes'));
      await tester.pumpAndSettle();

      expect(find.text('Could not save'), findsOneWidget);
      // The edits remain available.
      expect(_editorText(tester), 'edited');
    });

    testWidgets('a keystroke typed during a save stays dirty', (tester) async {
      final gate = Completer<bool>();
      await _pumpEditor(
        tester,
        onLoad: () async =>
            const CodeEditorLoadResult(text: 'original', byteSize: 8),
        onSave: (_) => gate.future,
      );
      await tester.pumpAndSettle();

      final controller = tester
          .widget<CodeEditor>(find.byType(CodeEditor))
          .controller!;
      controller.text = 'first edit';
      await tester.pump();

      await tester.tap(find.text('Save Changes'));
      await tester.pump();

      // Type while the write is in flight.
      controller.text = 'second edit';
      await tester.pump();

      gate.complete(true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(milliseconds: 700));

      // The save completed, but the later keystroke means Save stays enabled.
      final saveButton = tester.widget<AppButton>(
        find.widgetWithText(AppButton, 'Save Changes'),
      );
      expect(saveButton.onPressed, isNotNull);
      expect(_editorText(tester), 'second edit');
    });

    testWidgets('a save finishing after disposal is harmless', (tester) async {
      final gate = Completer<bool>();
      await _pumpEditor(
        tester,
        onLoad: () async =>
            const CodeEditorLoadResult(text: 'original', byteSize: 8),
        onSave: (_) => gate.future,
      );
      await tester.pumpAndSettle();

      tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!.text =
          'edited';
      await tester.pump();
      await tester.tap(find.text('Save Changes'));
      await tester.pump();

      // Remove the editor before the write resolves.
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      gate.complete(true);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
    });
  });
}
