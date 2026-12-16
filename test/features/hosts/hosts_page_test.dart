import 'dart:async';

import 'package:dev_stack/features/hosts/presentation/hosts_page.dart';
import 'package:dev_stack/features/hosts/presentation/providers/hosts_dependencies.dart';
import 'package:dev_stack/features/hosts/domain/hosts_document.dart';
import 'package:dev_stack/features/hosts/domain/hosts_document_port.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:re_editor/re_editor.dart';
import 'package:toastification/toastification.dart';

/// A scripted boundary whose reads and writes the test finishes by hand.
class _ScriptedPort implements HostsDocumentPort {
  _ScriptedPort({this.path = '/etc/hosts', this.writeResult = true});

  @override
  final String path;

  bool writeResult;
  final List<Completer<HostsDocument>> reads = [];
  final List<String> writes = [];

  @override
  Future<HostsDocument> read() {
    final completer = Completer<HostsDocument>();
    reads.add(completer);
    return completer.future;
  }

  @override
  Future<bool> write(String content) async {
    writes.add(content);
    return writeResult;
  }
}

Future<ProviderContainer> _pumpPage(
  WidgetTester tester,
  _ScriptedPort port,
) async {
  await tester.binding.setSurfaceSize(const Size(1200, 800));
  addTearDown(() => tester.binding.setSurfaceSize(null));

  final scope = ProviderContainer.test(
    overrides: [hostsDocumentPortProvider.overrideWithValue(port)],
  );
  addTearDown(scope.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: scope,
      child: ToastificationWrapper(child: MaterialApp(home: const HostsPage())),
    ),
  );
  await tester.pump();
  return scope;
}

String _editorText(WidgetTester tester) =>
    tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!.text;

/// Runs past the success toast's auto-close timer so no pending timer outlives
/// the test.
Future<void> _drainSaveTimers(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(milliseconds: 700));
  await tester.pump(const Duration(seconds: 4));
  await tester.pump(const Duration(milliseconds: 700));
}

void main() {
  group('HostsPage edited document', () {
    testWidgets('loads through the injected source and shows the path', (
      tester,
    ) async {
      final port = _ScriptedPort(path: '/tmp/hosts');
      await _pumpPage(tester, port);

      port.reads.single.complete(
        const HostsDocument(text: '127.0.0.1 localhost', byteSize: 15),
      );
      await tester.pumpAndSettle();

      expect(find.byType(CodeEditor), findsOneWidget);
      expect(find.text('/tmp/hosts'), findsOneWidget);
      expect(_editorText(tester), '127.0.0.1 localhost');
    });

    testWidgets('reload reuses the same source as the initial load', (
      tester,
    ) async {
      final port = _ScriptedPort();
      await _pumpPage(tester, port);
      port.reads.single.complete(const HostsDocument(text: 'v1', byteSize: 2));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Reload'));
      await tester.pump();
      expect(port.reads, hasLength(2));

      port.reads[1].complete(const HostsDocument(text: 'v2', byteSize: 2));
      await tester.pumpAndSettle();

      expect(_editorText(tester), 'v2');
    });

    testWidgets('Ctrl+E reloads through the same source', (tester) async {
      final port = _ScriptedPort();
      await _pumpPage(tester, port);
      port.reads.single.complete(const HostsDocument(text: 'v1', byteSize: 2));
      await tester.pumpAndSettle();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyE);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      expect(port.reads, hasLength(2));
      port.reads[1].complete(const HostsDocument(text: 'v2', byteSize: 2));
      await tester.pumpAndSettle();
      expect(_editorText(tester), 'v2');
    });

    testWidgets('a failed load recovers through Reload', (tester) async {
      final port = _ScriptedPort();
      await _pumpPage(tester, port);

      port.reads.single.completeError(
        const HostsReadException('File does not exist: /etc/hosts'),
      );
      await tester.pumpAndSettle();
      expect(find.text('File does not exist: /etc/hosts'), findsOneWidget);

      await tester.tap(find.text('Reload'));
      await tester.pump();
      expect(port.reads, hasLength(2));

      port.reads[1].complete(const HostsDocument(text: 'recovered', byteSize: 9));
      await tester.pumpAndSettle();

      // A successful active load replaces the stale error with the editor.
      expect(find.text('File does not exist: /etc/hosts'), findsNothing);
      expect(_editorText(tester), 'recovered');
    });

    testWidgets('a failed load recovers through Ctrl+E', (tester) async {
      final port = _ScriptedPort();
      await _pumpPage(tester, port);

      port.reads.single.completeError(
        const HostsReadException('File does not exist: /etc/hosts'),
      );
      await tester.pumpAndSettle();
      expect(find.text('File does not exist: /etc/hosts'), findsOneWidget);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyE);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(port.reads, hasLength(2));

      port.reads[1].complete(
        const HostsDocument(text: 'recovered', byteSize: 9),
      );
      await tester.pumpAndSettle();

      expect(find.text('File does not exist: /etc/hosts'), findsNothing);
      expect(_editorText(tester), 'recovered');
    });

    testWidgets('a stale failed load cannot overwrite a newer success', (
      tester,
    ) async {
      final port = _ScriptedPort();
      await _pumpPage(tester, port);

      // Ctrl+E starts a second generation while the first is still pending.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyE);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(port.reads, hasLength(2));

      // The newer read wins, then the older one fails late.
      port.reads[1].complete(const HostsDocument(text: 'newer', byteSize: 5));
      await tester.pumpAndSettle();
      port.reads[0].completeError(
        const HostsReadException('File does not exist: /etc/hosts'),
      );
      await tester.pumpAndSettle();

      expect(_editorText(tester), 'newer');
      expect(find.text('File does not exist: /etc/hosts'), findsNothing);

      // A save finishing after the load keeps the current content and never
      // resurrects the stale load error.
      tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!.text =
          'edited';
      await tester.pump();
      await tester.tap(find.text('Save Hosts'));
      await _drainSaveTimers(tester);
      expect(_editorText(tester), 'edited');
      expect(find.text('File does not exist: /etc/hosts'), findsNothing);
    });

    testWidgets('an actionable read failure keeps its message', (tester) async {
      final port = _ScriptedPort();
      await _pumpPage(tester, port);

      port.reads.single.completeError(
        const HostsReadException('File does not exist: /etc/hosts'),
      );
      await tester.pumpAndSettle();

      expect(find.text('File does not exist: /etc/hosts'), findsOneWidget);
      // No disk fallback for a failed injected load.
      expect(_editorTextOrNull(tester), isNull);
    });
  });

  group('HostsPage save', () {
    testWidgets('save writes the edited text through the controller', (
      tester,
    ) async {
      final port = _ScriptedPort();
      await _pumpPage(tester, port);
      port.reads.single.complete(
        const HostsDocument(text: '127.0.0.1 localhost', byteSize: 15),
      );
      await tester.pumpAndSettle();

      tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!.text =
          '127.0.0.1 localhost\n127.0.0.1 app.test';
      await tester.pump();

      await tester.tap(find.text('Save Hosts'));
      await _drainSaveTimers(tester);

      expect(port.writes, ['127.0.0.1 localhost\n127.0.0.1 app.test']);
    });

    testWidgets('a denied save leaves the edits in place', (tester) async {
      final port = _ScriptedPort(writeResult: false);
      await _pumpPage(tester, port);
      port.reads.single.complete(
        const HostsDocument(text: '127.0.0.1 localhost', byteSize: 15),
      );
      await tester.pumpAndSettle();

      tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!.text =
          '127.0.0.1 edited.test';
      await tester.pump();

      await tester.tap(find.text('Save Hosts'));
      await tester.pumpAndSettle();

      expect(port.writes, ['127.0.0.1 edited.test']);
      expect(_editorText(tester), '127.0.0.1 edited.test');
      expect(find.text('Could not save'), findsOneWidget);
    });
  });
}

/// The editor text when a code editor is mounted, otherwise null.
String? _editorTextOrNull(WidgetTester tester) {
  final finder = find.byType(CodeEditor);
  if (finder.evaluate().isEmpty) return null;
  return tester.widget<CodeEditor>(finder).controller?.text;
}
