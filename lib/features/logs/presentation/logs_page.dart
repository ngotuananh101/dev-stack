import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_text_size.dart';
import '../../../shared/utils/app_dialogs.dart';
import '../../../shared/widgets/app_button.dart';
import '../../../shared/widgets/app_icon_button.dart';
import '../../../shared/widgets/terminal_log_view.dart';
import '../domain/log_sources.dart';
import 'providers/logs_controller.dart';

class LogsPage extends ConsumerStatefulWidget {
  const LogsPage({super.key});

  @override
  ConsumerState<LogsPage> createState() => _LogsPageState();
}

class _LogsPageState extends ConsumerState<LogsPage> {
  bool _autoScroll = true;
  LogSelection? _terminalService;
  List<String>? _terminalServiceLines;

  List<String> _terminalLines(LogsViewState view) {
    final selection = view.selection;
    if (selection?.kind != LogSourceKind.service) {
      _terminalService = null;
      _terminalServiceLines = null;
      return view.lines;
    }
    // TerminalLogView treats a new list as new output. Apps republishes all
    // snapshots even when only a different service's output changed.
    if (_terminalService == selection &&
        listEquals(_terminalServiceLines, view.lines)) {
      return _terminalServiceLines!;
    }
    _terminalService = selection;
    return _terminalServiceLines = view.lines;
  }

  Future<void> _deleteLogFile(LogFileSource file) async {
    await AppDialogs.showConfirm(
      context: context,
      title: 'Delete Log File',
      text: 'Are you sure you want to delete ${file.name}?',
      confirmBtnText: 'DELETE',
      onConfirm: () async {
        if (!mounted) return;
        try {
          final deleted = await ref
              .read(logsControllerProvider.notifier)
              .deleteFile(file.path);
          if (deleted && mounted) {
            AppDialogs.showToast(context, 'File deleted successfully');
          }
        } catch (e) {
          if (mounted) {
            AppDialogs.showError(
              context,
              title: 'Delete failed',
              message: 'Could not delete the log file: $e',
            );
          }
        }
      },
    );
  }

  void _copyToClipboard(List<String> logs) {
    final text = logs.join('\n');
    Clipboard.setData(ClipboardData(text: text));
    AppDialogs.showToast(context, 'Logs copied to clipboard');
  }

  @override
  Widget build(BuildContext context) {
    final view = ref.watch(logsViewProvider);
    final lines = _terminalLines(view);
    final selection = view.selection;
    if (selection == null) {
      return const Scaffold(
        backgroundColor: AppColors.background,
        body: Center(
          child: Text(
            'No logs available (Install a service or check logs dir)',
            style: TextStyle(color: AppColors.textMuted),
          ),
        ),
      );
    }
    final isService = selection.kind == LogSourceKind.service;

    return Scaffold(
      backgroundColor: AppColors.background,
      body: Column(
        children: [
          // Compact Top Header with Select
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
            decoration: const BoxDecoration(
              color: AppColors.surface,
              border: Border(bottom: BorderSide(color: AppColors.border)),
            ),
            child: Row(
              children: [
                const Text(
                  'LOGS',
                  style: TextStyle(
                    fontSize: AppTextSize.xs,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.5,
                    color: AppColors.primary,
                  ),
                ),
                const SizedBox(width: 24),
                // Compact Grouped Dropdown. Expanding is what keeps the
                // dropdown usable when the window is narrow: it takes the
                // width the action buttons leave, instead of collapsing to
                // nothing and pushing the buttons out of view.
                Expanded(
                  child: Container(
                    height: 36, // Slightly taller for larger text
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(
                      color: AppColors.background,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<LogSelection>(
                        value: selection,
                        // Fills whatever width the toolbar leaves for it, so
                        // the dropdown shrinks with the window instead of
                        // pushing the action buttons out of view.
                        isExpanded: true,
                        dropdownColor: AppColors.surface,
                        borderRadius: BorderRadius.circular(8),
                        icon: const Icon(
                          Icons.keyboard_arrow_down_rounded,
                          color: AppColors.textMuted,
                          size: 20,
                        ),
                        style: const TextStyle(
                          fontSize: AppTextSize.xs, // Increased from xxs
                          color: AppColors.textPrimary,
                          fontFamily: 'Inter',
                        ),
                        onChanged: (value) {
                          if (value != null) {
                            ref
                                .read(logsControllerProvider.notifier)
                                .select(value);
                          }
                        },
                        items: [
                          // Group: Live Services
                          const DropdownMenuItem<LogSelection>(
                            enabled: false,
                            child: Text(
                              'LIVE SERVICES',
                              style: TextStyle(
                                fontSize:
                                    AppTextSize.xxs, // Slightly larger header
                                fontWeight: FontWeight.w900,
                                color: AppColors.textMuted,
                              ),
                            ),
                          ),
                          ...view.services.map(
                            (app) => DropdownMenuItem<LogSelection>(
                              value: (kind: LogSourceKind.service, id: app.id),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 8, // Slightly larger dot
                                    height: 8,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: app.isRunning
                                          ? AppColors.success
                                          : AppColors.error,
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  // The dropdown shrinks with the window, so
                                  // the label ellipsizes rather than forcing
                                  // the menu wider than its field.
                                  Expanded(
                                    child: Text(
                                      app.name,
                                      overflow: TextOverflow.ellipsis,
                                      maxLines: 1,
                                      style: const TextStyle(
                                        fontSize: AppTextSize
                                            .xs, // Increased from xxs
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          // Group: System Log Files
                          const DropdownMenuItem<LogSelection>(
                            enabled: false,
                            child: Text(
                              'SYSTEM LOG FILES',
                              style: TextStyle(
                                fontSize: AppTextSize.xs,
                                fontWeight: FontWeight.w900,
                                color: AppColors.textMuted,
                              ),
                            ),
                          ),
                          if (view.files.isEmpty)
                            const DropdownMenuItem<LogSelection>(
                              enabled: false,
                              child: Text(
                                '  (No files)',
                                style: TextStyle(
                                  fontSize: AppTextSize.xs,
                                  color: AppColors.textMuted,
                                  fontStyle: FontStyle.italic,
                                ),
                              ),
                            ),
                          ...view.files.map(
                            (file) => DropdownMenuItem<LogSelection>(
                              value: (kind: LogSourceKind.file, id: file.path),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.description_outlined,
                                    size: 14,
                                    color: AppColors.textMuted,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      file.name,
                                      overflow: TextOverflow.ellipsis,
                                      maxLines: 1,
                                      style: const TextStyle(
                                        fontSize: AppTextSize.xs,
                                      ), // Increased from xxs
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                // Compact Action Buttons. Wrapping lets the pair drop onto
                // a second line rather than being pushed out of view.
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    AppButton(
                      label: 'REFRESH',
                      icon: const Icon(Icons.refresh_rounded, size: 14),
                      onPressed: () =>
                          ref.read(logsControllerProvider.notifier).refresh(),
                      style: AppButtonStyle.secondary,
                    ),
                    if (isService) ...[
                      AppButton(
                        label: 'CLEAR',
                        icon: const Icon(
                          Icons.delete_outline_rounded,
                          size: 14,
                        ),
                        onPressed: () => ref
                            .read(logsControllerProvider.notifier)
                            .clearService(selection.id),
                        style: AppButtonStyle.danger,
                      ),
                    ] else ...[
                      AppButton(
                        label: 'DELETE',
                        icon: const Icon(
                          Icons.delete_forever_rounded,
                          size: 14,
                        ),
                        onPressed: () => _deleteLogFile(
                          view.files.firstWhere(
                            (file) => file.path == selection.id,
                          ),
                        ),
                        style: AppButtonStyle.danger,
                      ),
                    ],
                    AppIconButton(
                      icon: _autoScroll
                          ? LucideIcons.arrowDownCircle
                          : LucideIcons.pauseCircle,
                      tooltip: _autoScroll
                          ? 'Auto-scroll ON'
                          : 'Auto-scroll OFF',
                      onPressed: () =>
                          setState(() => _autoScroll = !_autoScroll),
                      color: _autoScroll
                          ? AppColors.success
                          : AppColors.textMuted,
                      size: AppIconButtonSize.md,
                    ),
                    AppIconButton(
                      icon: Icons.copy,
                      tooltip: 'Copy all',
                      onPressed: () => _copyToClipboard(view.lines),
                      size: AppIconButtonSize.md,
                    ),
                  ],
                ),
              ],
            ),
          ),
          // Full Width Terminal (Unified)
          Expanded(
            child: TerminalLogView(
              title: view.title,
              lines: lines,
              isModal: false,
              showHeader: false,
              autoScroll: _autoScroll,
              onAutoScrollChanged: (value) =>
                  setState(() => _autoScroll = value),
              statusWidget: view.truncated
                  ? const Text(
                      'showing the tail of the file',
                      style: TextStyle(
                        fontSize: AppTextSize.xs,
                        color: AppColors.textMuted,
                      ),
                    )
                  : null,
              onCopy: () => _copyToClipboard(view.lines),
            ),
          ),
        ],
      ),
    );
  }
}
