import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:re_editor/re_editor.dart';
import 'package:re_highlight/styles/atom-one-dark.dart';

import '../../../core/services/log_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_text_size.dart';
import '../../../shared/utils/app_dialogs.dart';
import '../../../shared/widgets/app_button.dart';
import '../../../shared/widgets/app_icon_button.dart';
import 'language_for_config.dart';

/// Threshold above which the editor shows a "large file" banner. The editor
/// still loads and renders lazily (re_editor only paints the visible lines
/// and parses highlighting in an isolate); this is UX feedback only, NOT a
/// cutoff.
const int kLargeFileBytes = 2 * 1024 * 1024; // 2 MB

/// Adds Ctrl+H as an extra activator for the replace panel (VS Code /
/// browser convention). re_editor only binds Ctrl+Alt+F by default and
/// leaves Ctrl+H unused, so this conflicts with nothing.
class _EditorShortcutsActivators extends CodeShortcutsActivatorsBuilder {
  const _EditorShortcutsActivators();

  @override
  List<ShortcutActivator>? build(CodeShortcutType type) {
    final defaults = const DefaultCodeShortcutsActivatorsBuilder().build(type);
    if (type == CodeShortcutType.replace) {
      return [
        ...?defaults,
        const SingleActivator(LogicalKeyboardKey.keyH, control: true),
      ];
    }
    return defaults;
  }
}

/// One successful custom load: the text and the actual byte size it came from.
///
/// The byte size is supplied by the source rather than derived from [text], so
/// a system-encoded file keeps its real size for the large-file banner.
class CodeEditorLoadResult {
  const CodeEditorLoadResult({required this.text, required this.byteSize});

  final String text;
  final int byteSize;
}

/// A custom load that failed with a message the editor should display.
///
/// Throwing this from [ConfigCodeEditor.onLoad] shows [message] in the editor
/// body; any other error keeps the existing "Failed to load file" message.
class CodeEditorLoadException implements Exception {
  const CodeEditorLoadException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// A reusable in-app code editor for config files, built on [re_editor].
///
/// Replaces the old "Open in Notepad++" flow. Reads the file on init, lets the
/// user edit inline with syntax highlighting + line numbers, and persists via
/// [onSave]. Large files are handled natively by re_editor (lazy viewport
/// rendering + isolate-based highlight parsing); [CodeHighlightThemeMode]
/// caps highlight parsing at 4 MB / 1 MB-per-line to avoid stack overflow.
class ConfigCodeEditor extends StatefulWidget {
  const ConfigCodeEditor({
    super.key,
    required this.filePath,
    this.onSave,
    this.onLoad,
    this.content,
    this.onReload,
    this.readOnly = false,
    this.saveLabel = 'Save Changes',
    this.showToolbar = true,
    this.createIfMissing = false,
    this.autofocus = false,
    this.focusNode,
    this.encoding = utf8,
    this.decodeFallback,
  });

  /// Absolute or virtual path of the file to edit.
  final String filePath;

  /// Optional in-memory content to display. If provided, file reading is skipped.
  final String? content;

  /// Optional callback invoked when the user taps Reload.
  /// If omitted, defaults to reloading from [filePath].
  final VoidCallback? onReload;

  /// Persists [content] to the file. Returns true on success. The caller owns
  /// the write semantics (e.g. hosts-file elevation, domain re-validation).
  final Future<bool> Function(String content)? onSave;

  /// Optional custom load source, parallel to [onSave].
  ///
  /// When provided, the initial load and Reload both read through it instead
  /// of the disk. The callback receives no [BuildContext]. Throw a
  /// [CodeEditorLoadException] for an actionable failure the editor should
  /// show; any other error keeps the generic "Failed to load file" message.
  /// A failed custom load never falls back to reading [filePath] from disk.
  final Future<CodeEditorLoadResult> Function()? onLoad;

  /// When true, the editor is read-only (no Save button).
  final bool readOnly;

  final String saveLabel;

  /// Whether to display the top toolbar (path, Find, Reload, Save).
  final bool showToolbar;

  /// When true, automatically creates an empty file if [filePath] does not exist.
  final bool createIfMissing;

  /// Whether the editor should request focus when mounted. Defaults to false.
  final bool autofocus;

  /// Optional external focus node for the editor.
  final FocusNode? focusNode;

  /// Encoding used to decode/encode the file content. Defaults to UTF-8.
  /// Pass [systemEncoding] for the Windows hosts file (non-ASCII hostnames).
  final Encoding encoding;

  /// Optional fallback decoder if [encoding].decode throws (e.g. mixed
  /// encodings). Defaults to lossy char-code decode.
  final String Function(List<int> bytes)? decodeFallback;

  @override
  State<ConfigCodeEditor> createState() => ConfigCodeEditorState();
}

/// The editor state, public so its owning page can drive the same Reload the
/// toolbar uses (for example from a page-level shortcut) without invalidating
/// a provider the editor no longer depends on.
class ConfigCodeEditorState extends State<ConfigCodeEditor> {
  late final CodeLineEditingController _controller;
  late final CodeFindController _findController;
  late final FocusNode _focusNode;
  final _scrollController = CodeScrollController();
  bool _isLoading = true;
  bool _isSaving = false;
  bool _dirty = false;
  int _fileBytes = 0;
  String? _loadError;

  /// Incremented on every edit. `_save` compares it across the await so a
  /// keystroke typed while the write was in flight is not marked clean.
  int _editRevision = 0;

  /// Incremented per [_loadFile] call; a load that finishes late must not
  /// clobber the content of a newer one.
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    // Build the line model exactly once. Calling `_loadFile()` for the
    // content branch used to assign `_controller.text` right after
    // `fromText()`, parsing the whole document twice on every open.
    final initialContent = widget.content;
    _controller = CodeLineEditingController.fromText(initialContent ?? '');
    _findController = CodeFindController(_controller);
    _focusNode = widget.focusNode ?? FocusNode();
    _controller.addListener(_onChanged);
    if (initialContent != null) {
      _fileBytes = _byteLength(initialContent);
      _isLoading = false;
    } else {
      _loadFile();
    }
  }

  static int _byteLength(String text) => utf8.encode(text).length;

  @override
  void didUpdateWidget(ConfigCodeEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    final pathChanged = widget.filePath != oldWidget.filePath;
    if (widget.content != null) {
      if (pathChanged || widget.content != oldWidget.content) {
        // Invalidate a pending file read even when the new source is inline.
        _loadFile();
      }
    } else if (pathChanged ||
        oldWidget.content != null ||
        widget.onLoad != oldWidget.onLoad) {
      // The new save callback already targets the next document. Never expose
      // the previous buffer under that path while its replacement is loading.
      if (pathChanged || oldWidget.content != null) _isLoading = true;
      _loadFile();
    }
  }

  @override
  void dispose() {
    _focusNode.unfocus();
    if (widget.focusNode == null) {
      _focusNode.dispose();
    }
    _controller.removeListener(_onChanged);
    _controller.dispose();
    _findController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onChanged() {
    _editRevision++;
    if (_dirty) return;
    _dirty = true;
    // re_editor's CodeEditor sets the controller's delegate during its own
    // initState, which fires notifyListeners while the framework is still
    // building this widget tree. Calling setState synchronously then throws
    // "setState/markNeedsBuild called during build". Defer to the next frame
    // so the dirty indicator flips without crashing the build phase.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else if (mounted) {
      setState(() {});
    }
  }

  Future<void> _loadFile() async {
    final generation = ++_loadGeneration;
    if (widget.content != null) {
      _controller.text = widget.content!;
      _fileBytes = _byteLength(widget.content!);
      _dirty = false;
      if (mounted) {
        setState(() {
          _isLoading = false;
          _loadError = null;
        });
      }
      return;
    }

    final onLoad = widget.onLoad;
    if (onLoad != null) {
      await _loadFromSource(onLoad, generation);
      return;
    }

    try {
      final file = File(widget.filePath);
      if (!await file.exists()) {
        if (widget.createIfMissing) {
          await file.parent.create(recursive: true);
          await file.writeAsString('');
        } else {
          if (!mounted || generation != _loadGeneration) return;
          setState(() {
            _isLoading = false;
            _loadError = 'File does not exist: ${widget.filePath}';
          });
          return;
        }
      }
      final bytes = await file.readAsBytes();
      if (!mounted || generation != _loadGeneration) return;
      _fileBytes = bytes.length;
      final text = await _decode(bytes);
      if (!mounted || generation != _loadGeneration) return;
      _controller.text = text;
      _dirty = false;
      setState(() {
        _isLoading = false;
        _loadError = null;
      });
    } catch (e) {
      AppLogger.error('ConfigCodeEditor load failed: $e');
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _isLoading = false;
        _loadError = 'Failed to load file: $e';
      });
    }
  }

  /// Loads through the injected [onLoad] source.
  ///
  /// A failed custom load never falls back to the disk: the source owns the
  /// read. A [CodeEditorLoadException] surfaces its message; any other error
  /// keeps the existing "Failed to load file" text so callers' log/display
  /// strings are preserved.
  Future<void> _loadFromSource(
    Future<CodeEditorLoadResult> Function() onLoad,
    int generation,
  ) async {
    try {
      final result = await onLoad();
      if (!mounted || generation != _loadGeneration) return;
      _fileBytes = result.byteSize;
      _controller.text = result.text;
      _dirty = false;
      setState(() {
        _isLoading = false;
        // A successful active load clears the previous failure so a retry
        // through Reload/Ctrl+E can recover. The generation guard above keeps
        // a newer load/save from being overwritten by this one.
        _loadError = null;
      });
    } catch (e) {
      if (e is! CodeEditorLoadException) {
        AppLogger.error('ConfigCodeEditor load failed: $e');
      }
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _isLoading = false;
        _loadError = e is CodeEditorLoadException
            ? e.message
            : 'Failed to load file: $e';
      });
    }
  }

  /// Decodes [bytes] with the configured encoding.
  ///
  /// Files above [_isolateDecodeThreshold] are decoded on a background
  /// isolate when the encoding is plain UTF-8: decoding several megabytes
  /// allocates as many string bytes and stalled the frame that opened the
  /// editor. Small files (and the Windows hosts file, which needs
  /// [systemEncoding] and a custom fallback) stay inline.
  static const int _isolateDecodeThreshold = 1024 * 1024;

  Future<String> _decode(List<int> bytes) async {
    final fallback = widget.decodeFallback ?? (b) => String.fromCharCodes(b);
    if (bytes.length > _isolateDecodeThreshold &&
        widget.encoding == utf8 &&
        widget.decodeFallback == null) {
      return Isolate.run(() => utf8.decode(bytes, allowMalformed: true));
    }
    try {
      return widget.encoding.decode(bytes);
    } catch (_) {
      return fallback(bytes);
    }
  }

  void _handleReload() {
    if (widget.onReload != null) {
      widget.onReload!();
    } else {
      _loadFile();
    }
  }

  /// Runs the same reload the toolbar's Reload button performs.
  ///
  /// A page can call this through a [GlobalKey<ConfigCodeEditorState>] so a
  /// page-level shortcut reloads through the editor's one source instead of
  /// invalidating an unobserved provider.
  void reload() => _handleReload();

  Future<void> _save() async {
    if (widget.readOnly || _isSaving || widget.onSave == null) return;
    final revisionAtSave = _editRevision;
    final text = _controller.text;
    setState(() => _isSaving = true);
    try {
      final ok = await widget.onSave!(text);
      if (ok) {
        // Only mark clean if nothing was typed while the write was in flight.
        if (_editRevision == revisionAtSave) _dirty = false;
        if (mounted) {
          setState(() {});
          AppDialogs.showToast(context, 'Saved successfully');
        }
      } else if (mounted) {
        AppDialogs.showError(
          context,
          title: 'Could not save',
          message: 'The write was denied — permission denied or UAC declined.',
        );
      }
    } catch (e) {
      AppLogger.error('ConfigCodeEditor save failed: $e');
      if (mounted) {
        AppDialogs.showError(context, title: 'Could not save', message: '$e');
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @visibleForTesting
  static CodeHighlightTheme buildHighlightTheme(String filePath) {
    return CodeHighlightTheme(
      languages: {
        'config': CodeHighlightThemeMode(mode: languageForConfigPath(filePath)),
      },
      theme: atomOneDarkTheme,
    );
  }

  /// Find/replace panel shown on top of the editor (Ctrl+F / Ctrl+Alt+F /
  /// Ctrl+H).
  /// re_editor provides all the logic via [CodeFindController]; this only
  /// builds the UI: find + replace inputs, match counter, prev/next,
  /// replace/replace-all, and case/regex toggles.
  ///
  /// The preferred height must collapse to zero while the panel is closed:
  /// re_editor reserves top padding equal to `preferredSize.height` whether
  /// or not the panel is open, so a fixed height would leave a blank strip
  /// above the code at all times. re_editor rebuilds whenever the controller
  /// notifies, so reading [CodeFindController.value] here stays in sync.
  PreferredSizeWidget _buildFindPanel(
    BuildContext context,
    CodeFindController controller,
    bool readOnly,
  ) {
    final value = controller.value;
    if (value == null) {
      return const PreferredSize(
        preferredSize: Size.zero,
        child: SizedBox.shrink(),
      );
    }

    final result = value.result;
    final matchCount = result?.matches.length ?? 0;
    final index = result?.index ?? -1;
    final counter = matchCount == 0
        ? 'No results'
        : '${index < 0 ? 0 : index + 1}/$matchCount';

    // Content height: 8px padding top/bottom + 32px input row, plus a
    // 6px gap and a second 32px row in replace mode. re_editor reserves
    // exactly this height, so keep it tight instead of a fixed 120px.
    final height = value.replaceMode ? 86.0 : 48.0;

    return PreferredSize(
      preferredSize: Size.fromHeight(height),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: AppColors.surface,
          border: Border(bottom: BorderSide(color: AppColors.border)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Find row
            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 32,
                    child: TextField(
                      controller: controller.findInputController,
                      focusNode: controller.findInputFocusNode,
                      style: const TextStyle(
                        fontSize: AppTextSize.xs,
                        color: AppColors.textPrimary,
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        hintText: 'Find',
                        hintStyle: const TextStyle(
                          color: AppColors.textPlaceholder,
                          fontSize: AppTextSize.xs,
                        ),
                        filled: true,
                        fillColor: AppColors.background,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: const BorderSide(color: AppColors.border),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                _toggleButton(
                  label: 'Aa',
                  active: value.option.caseSensitive,
                  tooltip: 'Match case (Ctrl+Alt+C)',
                  onTap: controller.toggleCaseSensitive,
                ),
                const SizedBox(width: 4),
                _toggleButton(
                  label: '.*',
                  active: value.option.regex,
                  tooltip: 'Regex (Ctrl+Alt+R)',
                  onTap: controller.toggleRegex,
                ),
                const SizedBox(width: 8),
                Text(
                  counter,
                  style: const TextStyle(
                    fontSize: AppTextSize.xs,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(width: 8),
                _iconButton(
                  icon: Icons.keyboard_arrow_up,
                  tooltip: 'Previous (Shift+Enter)',
                  onTap: controller.previousMatch,
                ),
                _iconButton(
                  icon: Icons.keyboard_arrow_down,
                  tooltip: 'Next (Enter)',
                  onTap: controller.nextMatch,
                ),
                _iconButton(
                  icon: Icons.close,
                  tooltip: 'Close (Esc)',
                  onTap: controller.close,
                ),
              ],
            ),
            // Replace row (only in replace mode)
            if (value.replaceMode) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 32,
                      child: TextField(
                        controller: controller.replaceInputController,
                        focusNode: controller.replaceInputFocusNode,
                        style: const TextStyle(
                          fontSize: AppTextSize.xs,
                          color: AppColors.textPrimary,
                        ),
                        decoration: InputDecoration(
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 6,
                          ),
                          hintText: 'Replace',
                          hintStyle: const TextStyle(
                            color: AppColors.textPlaceholder,
                            fontSize: AppTextSize.xs,
                          ),
                          filled: true,
                          fillColor: AppColors.background,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide: const BorderSide(
                              color: AppColors.border,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  AppButton(
                    label: 'Replace',
                    onPressed: readOnly ? null : controller.replaceMatch,
                    style: AppButtonStyle.ghost,
                  ),
                  AppButton(
                    label: 'Replace All',
                    onPressed: readOnly ? null : controller.replaceAllMatches,
                    style: AppButtonStyle.ghost,
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _toggleButton({
    required String label,
    required bool active,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: active ? AppColors.accent : AppColors.background,
        borderRadius: BorderRadius.circular(4),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(4),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Text(
              label,
              style: TextStyle(
                fontSize: AppTextSize.xs,
                fontWeight: FontWeight.bold,
                color: active ? AppColors.textOnColor : AppColors.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _iconButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return AppIconButton(icon: icon, tooltip: tooltip, onPressed: onTap);
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_loadError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _loadError!,
                style: const TextStyle(color: AppColors.error),
                textAlign: TextAlign.center,
              ),
              // Without a recovery affordance the page-level Reload/Ctrl+E
              // shortcuts are the only way out of the error frame. The button
              // performs the same reload as the toolbar, so even a standalone
              // editor can retry a failed injected load.
              if (widget.showToolbar) ...[
                const SizedBox(height: 16),
                AppButton(
                  label: 'Reload',
                  onPressed: _handleReload,
                  icon: const Icon(Icons.refresh, size: 14),
                  style: AppButtonStyle.outline,
                ),
              ],
            ],
          ),
        ),
      );
    }

    final large = _fileBytes > kLargeFileBytes;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Toolbar
        if (widget.showToolbar)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    widget.filePath,
                    style: const TextStyle(
                      fontSize: AppTextSize.xs,
                      fontFamily: 'monospace',
                      color: AppColors.textMuted,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (large)
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Tooltip(
                      message:
                          'Large file (${(_fileBytes / 1024 / 1024).toStringAsFixed(1)} MB) — '
                          'editor may be slower; highlighting is capped above 4 MB.',
                      child: const Icon(
                        Icons.warning_amber_rounded,
                        size: 16,
                        color: AppColors.warning,
                      ),
                    ),
                  ),
                const SizedBox(width: 8),
                AppButton(
                  label: 'Find',
                  onPressed: () {
                    _findController.findMode();
                    _findController.focusOnFindInput();
                  },
                  icon: const Icon(Icons.search, size: 14),
                  style: AppButtonStyle.outline,
                ),
                const SizedBox(width: 8),
                AppButton(
                  label: 'Reload',
                  onPressed: _handleReload,
                  icon: const Icon(Icons.refresh, size: 14),
                  style: AppButtonStyle.outline,
                ),
                if (!widget.readOnly && widget.onSave != null) ...[
                  const SizedBox(width: 8),
                  AppButton(
                    label: widget.saveLabel,
                    onPressed: (_isSaving || !_dirty) ? null : _save,
                    icon: const Icon(Icons.save, size: 14),
                    style: AppButtonStyle.success,
                    isLoading: _isSaving,
                  ),
                ],
              ],
            ),
          ),
        // Editor
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              color: AppColors.background,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.border),
            ),
            child: CodeEditor(
              controller: _controller,
              scrollController: _scrollController,
              findController: _findController,
              findBuilder: _buildFindPanel,
              shortcutsActivatorsBuilder: const _EditorShortcutsActivators(),
              autofocus: widget.autofocus,
              focusNode: _focusNode,
              readOnly: widget.readOnly,
              style: CodeEditorStyle(
                fontSize: AppTextSize.xs,
                fontFamily: 'monospace',
                // re_editor reads these from Flutter's Theme.of when left
                // unset, and the app runs on material_ui's MaterialApp, so
                // they would fall back to the light defaults: near-black
                // text on the dark background, purple selection/cursor.
                textColor: AppColors.textPrimary,
                selectionColor: AppColors.primary.withValues(alpha: 0.4),
                highlightColor: AppColors.primary.withValues(alpha: 0.4),
                cursorColor: AppColors.primary,
                backgroundColor: AppColors.background,
                codeTheme: buildHighlightTheme(widget.filePath),
              ),
              indicatorBuilder:
                  (context, editingController, chunkController, notifier) {
                    return Row(
                      children: [
                        DefaultCodeLineNumber(
                          controller: editingController,
                          notifier: notifier,
                        ),
                        const SizedBox(width: 8),
                        DefaultCodeChunkIndicator(
                          width: 16,
                          controller: chunkController,
                          notifier: notifier,
                        ),
                      ],
                    );
                  },
            ),
          ),
        ),
      ],
    );
  }
}
