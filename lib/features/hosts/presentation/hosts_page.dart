import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../shared/widgets/code_editor/config_code_editor.dart';
import '../domain/hosts_document.dart';
import 'providers/hosts_controller.dart';

class HostsPage extends ConsumerStatefulWidget {
  const HostsPage({super.key});

  @override
  ConsumerState<HostsPage> createState() => _HostsPageState();
}

class _HostsPageState extends ConsumerState<HostsPage> {
  final _editorKey = GlobalKey<ConfigCodeEditorState>();

  Future<CodeEditorLoadResult> _load() async {
    final controller = ref.read(hostsControllerProvider);
    final result = await controller.load();
    return switch (result) {
      HostsLoaded(:final document) => CodeEditorLoadResult(
        text: document.text,
        byteSize: document.byteSize,
      ),
      HostsLoadFailed(:final message) => throw CodeEditorLoadException(message),
    };
  }

  Future<bool> _save(String content) {
    return ref.read(hostsControllerProvider).save(content);
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(hostsControllerProvider);
    return CallbackShortcuts(
      bindings: {
        // Ctrl+E reloads through the editor's own source, the same one the
        // toolbar's Reload button uses.
        const SingleActivator(LogicalKeyboardKey.keyE, control: true): () {
          _editorKey.currentState?.reload();
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: AppColors.background,
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: ConfigCodeEditor(
              key: _editorKey,
              filePath: controller.path,
              onLoad: _load,
              onSave: _save,
              saveLabel: 'Save Hosts',
            ),
          ),
        ),
      ),
    );
  }
}
