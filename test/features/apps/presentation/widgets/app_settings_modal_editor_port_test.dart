import 'package:dev_stack/features/apps/data/php_settings_provider.dart';
import 'package:dev_stack/features/apps/domain/app_editor_files.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/apps/domain/php_extension.dart';
import 'package:dev_stack/features/apps/presentation/providers/apps_controller.dart';
import 'package:dev_stack/features/apps/presentation/widgets/app_settings_modal.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:re_editor/re_editor.dart';

/// Records every path the modal asks the port about.
final class _RecordingEditorFiles implements AppEditorFiles {
  _RecordingEditorFiles({this.path, this.onDisk = true});

  String? path;
  final bool onDisk;
  final List<String> readPaths = [];
  final List<(String, String)> writes = [];

  @override
  String? configPath(AppModel app) => path;

  @override
  Future<AppConfigFile> read(String path) async {
    readPaths.add(path);
    if (!onDisk) throw AppConfigFileMissingException(path);
    return const AppConfigFile(text: 'worker_processes 1;', byteSize: 19);
  }

  @override
  Future<bool> write(String path, String content) async {
    writes.add((path, content));
    return true;
  }
}

/// A PHP settings notifier with no file access.
class _NoPhpSettings extends PhpSettings {
  @override
  Future<List<PhpExtension>> getExtensions(
    AppModel app, [
    String? iniContent,
  ]) async => const [];
}

void main() {
  setUp(TestWidgetsFlutterBinding.ensureInitialized);

  final nginx = AppModel(
    appId: 'nginx',
    name: 'Nginx',
    categories: const ['webserver'],
    groupName: 'webserver',
    versions: const ['1.27'],
    location: '/tmp/nginx',
  );

  Future<void> mount(WidgetTester tester, _RecordingEditorFiles files) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(const Size(800, 600)));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appEditorFilesProvider.overrideWithValue(files),
          phpSettingsProvider.overrideWith(_NoPhpSettings.new),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: AppSettingsModal(app: nginx, onClose: () {}),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Nginx is a webserver app, so the config tab sits at index 1 and only
  /// builds (and loads) once selected.
  Future<void> openConfigTab(WidgetTester tester) async {
    await tester.tap(find.text('nginx.conf'));
    await tester.pumpAndSettle();
  }

  testWidgets('the config tab reads exactly the path it presents', (
    tester,
  ) async {
    final files = _RecordingEditorFiles(path: '/tmp/nginx/conf/nginx.conf');
    await mount(tester, files);
    await openConfigTab(tester);

    expect(files.readPaths, ['/tmp/nginx/conf/nginx.conf']);
    expect(
      tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!.text,
      'worker_processes 1;',
    );
  });

  testWidgets('a save writes the presented path, not a re-resolved one', (
    tester,
  ) async {
    final files = _RecordingEditorFiles(path: '/tmp/nginx/conf/nginx.conf');
    await mount(tester, files);
    await openConfigTab(tester);

    tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!.text =
        'worker_processes 2;';
    await tester.pump();

    // A fallback file appears while the draft is dirty. Rebuild the modal
    // without replacing its State, then explicitly reload after saving.
    files.path = '/tmp/nginx/conf/other.conf';
    tester.element(find.byType(AppSettingsModal)).markNeedsBuild();
    await tester.pumpAndSettle();
    expect(find.text('/tmp/nginx/conf/nginx.conf'), findsOneWidget);
    expect(files.readPaths, ['/tmp/nginx/conf/nginx.conf']);

    await tester.tap(find.text('Save Changes'));
    await tester.pumpAndSettle();

    expect(files.writes.single.$1, '/tmp/nginx/conf/nginx.conf');
    expect(files.writes.single.$2, contains('worker_processes 2;'));

    await tester.tap(find.text('Reload'));
    await tester.pumpAndSettle();
    expect(files.readPaths, [
      '/tmp/nginx/conf/nginx.conf',
      '/tmp/nginx/conf/nginx.conf',
    ]);
    expect(
      tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!.text,
      'worker_processes 1;',
    );

    // The success toast owns a dismissal timer; let it expire before the
    // widget tree is disposed.
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a missing file keeps the editor copy', (tester) async {
    final files = _RecordingEditorFiles(
      path: '/tmp/nginx/conf/missing.conf',
      onDisk: false,
    );
    await mount(tester, files);
    await openConfigTab(tester);

    expect(
      find.text('File does not exist: /tmp/nginx/conf/missing.conf'),
      findsOneWidget,
    );
  });

  testWidgets('no resolved path keeps the legacy message', (tester) async {
    final files = _RecordingEditorFiles(path: null);
    await mount(tester, files);
    await openConfigTab(tester);

    expect(files.readPaths, isEmpty);
    expect(
      find.text('Config file path not found for this app.'),
      findsOneWidget,
    );
  });
}
