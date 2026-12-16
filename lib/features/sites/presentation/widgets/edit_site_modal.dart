import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:dev_stack/core/services/directory_picker.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_text_size.dart';
import '../../domain/site_model.dart';
import '../../domain/site_validators.dart';
import '../providers/sites_controller.dart';
import '../site_editor_options.dart';
import '../../../../shared/widgets/app_button.dart';
import '../../../../shared/widgets/app_icon_button.dart';
import '../../../../shared/widgets/app_modal_header.dart';
import '../../../../shared/widgets/app_text_field.dart';
import '../../../../shared/widgets/code_editor/config_code_editor.dart';
import '../../../../shared/utils/app_dialogs.dart';
import '../../../../shared/utils/modal_sizing.dart';

class EditSiteModal extends ConsumerStatefulWidget {
  final SiteModel site;
  final VoidCallback onClose;

  const EditSiteModal({super.key, required this.site, required this.onClose});

  @override
  ConsumerState<EditSiteModal> createState() => _EditSiteModalState();
}

class _EditSiteModalState extends ConsumerState<EditSiteModal> {
  @override
  Widget build(BuildContext context) {
    final dims = modalDimensions(context, ModalSize.xl);
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: dims.insetPadding,
      child: Container(
        width: dims.width,
        constraints: BoxConstraints(
          maxHeight:
              MediaQuery.of(context).size.height * kModalMaxHeightFraction,
        ),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.border),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.5),
              blurRadius: 20,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        child: DefaultTabController(
          length: 4,
          child: Column(
            children: [
              _buildHeader(),
              _buildTabBar(),
              Expanded(
                child: TabBarView(
                  children: [
                    _GeneralTab(site: widget.site),
                    _ConfigTab(site: widget.site),
                    _SslTab(site: widget.site),
                    _LogTab(site: widget.site),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return AppModalHeader(
      icon: LucideIcons.globe,
      title: 'Site Settings: ${widget.site.domain}',
      subtitle: 'Manage configuration, SSL certificates, and logs',
      onClose: widget.onClose,
    );
  }

  Widget _buildTabBar() {
    return Container(
      height: 48,
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(bottom: BorderSide(color: AppColors.border)),
      ),
      child: const Align(
        alignment: Alignment.centerLeft,
        child: TabBar(
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          tabs: [
            Tab(text: 'General'),
            Tab(text: 'Config'),
            Tab(text: 'SSL'),
            Tab(text: 'Logs'),
          ],
        ),
      ),
    );
  }
}

class _GeneralTab extends ConsumerStatefulWidget {
  final SiteModel site;
  const _GeneralTab({required this.site});

  @override
  ConsumerState<_GeneralTab> createState() => _GeneralTabState();
}

class _GeneralTabState extends ConsumerState<_GeneralTab> {
  final _formKey = GlobalKey<FormState>();
  late TextEditingController _domainController;
  late TextEditingController _rootDirController;
  late TextEditingController _proxyTargetController;
  late TextEditingController _commandController;
  late TextEditingController _portController;
  late String _siteType;
  String? _selectedPhpAppId;
  late bool _useSsl;
  bool _isSaving = false;

  /// Preset CLI definitions. When a non-custom preset is selected, its command
  /// and port are written into [_commandController] / [_portController].
  final Map<String, ({String name, String command, int port})> _cliPresets = {
    'node_npm': (name: 'Node.js (npm)', command: 'npm run dev', port: 3000),
    'node_pnpm': (name: 'Node.js (pnpm)', command: 'pnpm dev', port: 3000),
    'node_yarn': (name: 'Node.js (yarn)', command: 'yarn dev', port: 3000),
    'bun': (name: 'Bun', command: 'bun dev', port: 3000),
    'deno': (name: 'Deno', command: 'deno task dev', port: 8000),
    'custom': (name: 'Custom', command: '', port: 3000),
  };
  late String _selectedPreset;
  bool _autoStart = false;

  /// Returns the preset key whose command matches [command], or `'custom'` when
  /// the command does not correspond to any preset.
  String _presetForCommand(String? command) {
    final trimmed = command?.trim() ?? '';
    for (final entry in _cliPresets.entries) {
      if (entry.value.command == trimmed) return entry.key;
    }
    return 'custom';
  }

  @override
  void initState() {
    super.initState();
    _domainController = TextEditingController(text: widget.site.domain);
    _rootDirController = TextEditingController(text: widget.site.rootDir);
    _proxyTargetController = TextEditingController(
      text: widget.site.proxyTarget ?? '',
    );
    _siteType = widget.site.siteType;
    _useSsl = widget.site.useSsl;
    _commandController = TextEditingController(
      text: widget.site.command ?? 'npm run dev',
    );
    _portController = TextEditingController(
      text: widget.site.port?.toString() ?? '3000',
    );
    _autoStart = widget.site.autoStart;
    _selectedPreset = _presetForCommand(widget.site.command);
  }

  @override
  void dispose() {
    _domainController.dispose();
    _rootDirController.dispose();
    _proxyTargetController.dispose();
    _commandController.dispose();
    _portController.dispose();
    super.dispose();
  }

  Future<void> _pickDirectory() async {
    String? result = await pickLocalDirectory();
    if (result != null) {
      setState(() => _rootDirController.text = result);
    }
  }

  Future<void> _handleSave() async {
    if (!_formKey.currentState!.validate()) return;
    if (_siteType == 'php' && _selectedPhpAppId == null) {
      AppDialogs.showError(
        context,
        title: 'PHP version required',
        message: 'Please select a PHP version before saving.',
      );
      return;
    }

    setState(() => _isSaving = true);
    try {
      await ref
          .read(sitesProvider.notifier)
          .updateSite(
            id: widget.site.id,
            domain: _domainController.text.trim(),
            rootDir: _siteType == 'proxy' ? '' : _rootDirController.text.trim(),
            siteType: _siteType,
            phpAppId: _siteType == 'php' ? _selectedPhpAppId : null,
            proxyTarget: _siteType == 'proxy'
                ? _proxyTargetController.text.trim()
                : null,
            command: _siteType == 'cli' ? _commandController.text.trim() : null,
            port: _siteType == 'cli'
                ? int.tryParse(_portController.text.trim())
                : null,
            autoStart: _siteType == 'cli' ? _autoStart : false,
            useSsl: _useSsl,
          );
      if (mounted) {
        AppDialogs.showToast(context, 'General settings updated');
      }
    } catch (e) {
      if (mounted) {
        AppDialogs.showErrorFrom(context, e, title: 'Could not save site');
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Installed PHP versions are a typed projection from composition; the
    // Sites form never imports the Apps catalog.
    final phpOptionsAsync = ref.watch(sitePhpOptionsProvider);

    return phpOptionsAsync.when(
      data: (phpOptions) {
        if (_selectedPhpAppId == null && phpOptions.isNotEmpty) {
          final match = phpOptions.indexWhere(
            (option) =>
                widget.site.phpVersion != null &&
                option.appId.contains(widget.site.phpVersion!),
          );
          _selectedPhpAppId = match != -1
              ? phpOptions[match].appId
              : phpOptions.first.appId;
        }

        return Padding(
          padding: const EdgeInsets.all(24.0),
          child: Form(
            key: _formKey,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildLabel('Domain Name'),
                  AppTextField(
                    controller: _domainController,
                    enabled: false,
                    hint: 'e.g. my-project.test',
                    prefixIcon: LucideIcons.atSign,
                    validator: (v) =>
                        (v == null || v.isEmpty) ? 'Required' : null,
                  ),
                  const SizedBox(height: 20),
                  _buildLabel('Site Type'),
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    children: [
                      _buildTypeOption('PHP', 'php', LucideIcons.code),
                      _buildTypeOption(
                        'Static',
                        'static',
                        LucideIcons.fileCode,
                      ),
                      _buildTypeOption('Proxy', 'proxy', LucideIcons.shuffle),
                      _buildTypeOption('CLI App', 'cli', LucideIcons.terminal),
                    ],
                  ),
                  const SizedBox(height: 20),

                  // --- CLI App options ---
                  // When the site type is CLI, surface the preset (which
                  // auto-fills command + port), the start command, the internal
                  // port and the auto-start toggle that CliProcessManager uses to
                  // spawn and proxy the process.
                  if (_siteType == 'cli') ...[
                    _buildLabel('Preset'),
                    _buildPresetDropdown(),
                    const SizedBox(height: 20),
                    _buildLabel('Start Command'),
                    AppTextField(
                      controller: _commandController,
                      hint: 'e.g. npm run dev',
                      prefixIcon: LucideIcons.terminal,
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) {
                          return 'Please enter a start command';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 20),
                    _buildLabel('Internal Port'),
                    AppTextField(
                      controller: _portController,
                      hint: 'e.g. 3000',
                      prefixIcon: LucideIcons.server,
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) {
                          return 'Please enter a port';
                        }
                        final parsed = int.tryParse(value.trim());
                        if (parsed == null || parsed < 1 || parsed > 65535) {
                          return 'Enter a valid port (1-65535)';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 20),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Auto-start on launch',
                          style: const TextStyle(
                            color: AppColors.textSecondary,
                            fontSize: AppTextSize.xs,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Switch(
                          value: _autoStart,
                          onChanged: (v) => setState(() => _autoStart = v),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                  ],

                  if (_siteType != 'proxy') ...[
                    _buildLabel('Root Directory'),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: AppTextField(
                            controller: _rootDirController,
                            hint: 'Path to project',
                            prefixIcon: LucideIcons.folder,
                            validator: (v) =>
                                (v == null || v.isEmpty) ? 'Required' : null,
                          ),
                        ),
                        const SizedBox(width: 12),
                        AppButton(
                          style: AppButtonStyle.secondary,
                          height: kMinInteractiveDimension,
                          icon: const Icon(LucideIcons.folderOpen, size: 18),
                          onPressed: _pickDirectory,
                          label: '',
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                  ],

                  if (_siteType == 'proxy') ...[
                    _buildLabel('Proxy Target URL'),
                    AppTextField(
                      controller: _proxyTargetController,
                      hint: 'e.g. http://localhost:3000',
                      prefixIcon: LucideIcons.link,
                      validator: (value) {
                        if (value == null || value.isEmpty) {
                          return 'Please enter a target URL';
                        }
                        try {
                          validateSiteProxyTarget(value);
                        } on ArgumentError catch (e) {
                          return e.message.toString();
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 20),
                  ],

                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (_siteType == 'php')
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _buildLabel('PHP Version'),
                              Container(
                                height: 36,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                decoration: BoxDecoration(
                                  color: AppColors.surface,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: AppColors.border),
                                ),
                                child: DropdownButtonHideUnderline(
                                  child: DropdownButton<String>(
                                    value: _selectedPhpAppId,
                                    isExpanded: true,
                                    dropdownColor: AppColors.surface,
                                    borderRadius: BorderRadius.circular(8),
                                    icon: const Icon(
                                      LucideIcons.chevronDown,
                                      size: 16,
                                      color: AppColors.textMuted,
                                    ),
                                    items: phpOptions
                                        .map(
                                          (option) => DropdownMenuItem(
                                            value: option.appId,
                                            child: Text(
                                              option.name,
                                              style: const TextStyle(
                                                fontSize: AppTextSize.xs,
                                                color: AppColors.textPrimary,
                                              ),
                                            ),
                                          ),
                                        )
                                        .toList(),
                                    onChanged: (v) =>
                                        setState(() => _selectedPhpAppId = v),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        )
                      else
                        const Spacer(),
                      const SizedBox(width: 24),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _buildLabel('SSL'),
                          Switch(
                            value: _useSsl,
                            onChanged: (v) => setState(() => _useSsl = v),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  Align(
                    alignment: Alignment.bottomRight,
                    child: AppButton(
                      label: 'Save General Settings',
                      icon: const Icon(LucideIcons.save, size: 14),
                      style: AppButtonStyle.success,
                      isLoading: _isSaving,
                      onPressed: _handleSave,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: Text('Error: $e')),
    );
  }

  Widget _buildTypeOption(String label, String value, IconData icon) {
    final isSelected = _siteType == value;
    return InkWell(
      onTap: () => setState(() => _siteType = value),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: isSelected
              ? AppColors.primary.withValues(alpha: 0.1)
              : AppColors.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isSelected ? AppColors.primary : AppColors.border,
            width: isSelected ? 1.5 : 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 16,
              color: isSelected ? AppColors.primary : AppColors.textMuted,
            ),
            const SizedBox(width: 8),
            Text(
              label,
              style: TextStyle(
                fontSize: AppTextSize.xs,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                color: isSelected ? AppColors.primary : AppColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPresetDropdown() {
    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: _selectedPreset,
          isExpanded: true,
          style: const TextStyle(
            fontSize: AppTextSize.xs,
            color: AppColors.textPrimary,
          ),
          dropdownColor: AppColors.surface,
          borderRadius: BorderRadius.circular(8),
          icon: const Icon(
            LucideIcons.chevronDown,
            size: 16,
            color: AppColors.textMuted,
          ),
          items: _cliPresets.entries.map((entry) {
            return DropdownMenuItem(
              value: entry.key,
              child: Text(
                entry.value.name,
                style: const TextStyle(
                  fontSize: AppTextSize.xs,
                  color: AppColors.textPrimary,
                ),
              ),
            );
          }).toList(),
          onChanged: (val) {
            if (val == null) return;
            setState(() {
              _selectedPreset = val;
              // Auto-fill command and port from the preset, unless the user
              // explicitly chose "Custom" (which leaves their input untouched).
              if (val != 'custom') {
                final preset = _cliPresets[val]!;
                _commandController.text = preset.command;
                _portController.text = preset.port.toString();
              }
            });
          },
        ),
      ),
    );
  }

  Widget _buildLabel(String label) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      label,
      style: const TextStyle(
        color: AppColors.textSecondary,
        fontSize: AppTextSize.xs,
        fontWeight: FontWeight.bold,
      ),
    ),
  );

  // _buildTextField removed: replaced with AppTextField from shared widgets.
}

class _ConfigTab extends ConsumerStatefulWidget {
  final SiteModel site;
  const _ConfigTab({required this.site});

  @override
  ConsumerState<_ConfigTab> createState() => _ConfigTabState();
}

class _ConfigTabState extends ConsumerState<_ConfigTab> {
  String _selectedType = 'nginx';

  @override
  Widget build(BuildContext context) {
    // Capture the type and site this editor instance is built for. The callbacks
    // outlive this build: a tab switch rebuilds this widget with a new type,
    // while a save already dispatched from the previous instance must still
    // read and write the file it was opened with, not whatever is selected now.
    final type = _selectedType;
    final site = widget.site;

    // The typed editor-file boundary owns the managed path; the editor reads
    // lazily through the same port when it opens or reloads.
    final configPath = ref
        .read(sitesProvider.notifier)
        .configPath(type, site.domain);

    return Padding(
      padding: const EdgeInsets.all(24.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              for (var i = 0; i < siteConfigEditorOptions.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                _buildTypeButton(
                  siteConfigEditorOptions[i].id,
                  siteConfigEditorOptions[i].label,
                ),
              ],
            ],
          ),
          const SizedBox(height: 16),
          Expanded(
            child: ConfigCodeEditor(
              key: ValueKey('$type-${site.domain}'),
              filePath: configPath,
              createIfMissing: true,
              onLoad: () async {
                final file = await ref
                    .read(sitesProvider.notifier)
                    .readConfig(site, type);
                return CodeEditorLoadResult(
                  text: file.text,
                  byteSize: file.byteSize,
                );
              },
              onSave: (newContent) async {
                await ref
                    .read(sitesProvider.notifier)
                    .saveConfig(site, type, newContent);
                return true;
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTypeButton(String type, String label) {
    final isSelected = _selectedType == type;
    return InkWell(
      onTap: () {
        setState(() => _selectedType = type);
      },
      borderRadius: BorderRadius.circular(8),
      child: Container(
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
          color: isSelected
              ? AppColors.accent.withValues(alpha: 0.1)
              : AppColors.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isSelected ? AppColors.accent : AppColors.border,
          ),
        ),
        child: Center(
          widthFactor: 1.0,
          child: Text(
            label,
            style: TextStyle(
              fontSize: AppTextSize.xs,
              color: isSelected ? AppColors.accent : AppColors.textSecondary,
              fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
            ),
          ),
        ),
      ),
    );
  }
}

class _SslTab extends ConsumerStatefulWidget {
  final SiteModel site;
  const _SslTab({required this.site});

  @override
  ConsumerState<_SslTab> createState() => _SslTabState();
}

class _SslTabState extends ConsumerState<_SslTab> {
  String _selectedFile = 'cert';
  final TextEditingController _controller = TextEditingController();
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadSslFiles();
  }

  Future<void> _loadSslFiles() async {
    setState(() => _isLoading = true);
    final files = await ref
        .read(sitesProvider.notifier)
        .getSslFiles(widget.site);
    _controller.text = files[_selectedFile] ?? '';
    setState(() => _isLoading = false);
  }

  Future<void> _saveSslFile() async {
    await ref
        .read(sitesProvider.notifier)
        .saveSslFile(widget.site, _selectedFile, _controller.text);
    if (mounted) {
      AppDialogs.showToast(context, 'SSL file saved successfully');
    }
  }

  Future<void> _regenerate() async {
    await ref.read(sitesProvider.notifier).regenerateSsl(widget.site);
    if (mounted) {
      AppDialogs.showToast(context, 'SSL certificate regenerated');
      _loadSslFiles();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(24.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _buildTypeButton(
                        'cert',
                        'Certificate',
                        tooltip: 'Certificate (cert.pem)',
                      ),
                      const SizedBox(width: 8),
                      _buildTypeButton(
                        'key',
                        'Private Key',
                        tooltip: 'Private Key (key.pem)',
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              AppButton(
                style: AppButtonStyle.outline,
                icon: const Icon(LucideIcons.refreshCcw, size: 14),
                label: 'Regenerate SSL',
                onPressed: _regenerate,
                textColor: AppColors.accent,
              ),
              const SizedBox(width: 8),
              AppButton(
                style: AppButtonStyle.success,
                icon: const Icon(LucideIcons.save, size: 14),
                label: 'Save Changes',
                onPressed: _saveSslFile,
              ),
            ],
          ),
          const SizedBox(height: 16),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : Container(
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: AppColors.background,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: TextField(
                      controller: _controller,
                      expands: true,
                      maxLines: null,
                      style: const TextStyle(
                        color: AppColors.textPrimary,
                        fontFamily: 'monospace',
                        fontSize: AppTextSize.xs,
                      ),
                      decoration: const InputDecoration(
                        contentPadding: EdgeInsets.all(16),
                        border: InputBorder.none,
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildTypeButton(String type, String label, {String? tooltip}) {
    final isSelected = _selectedFile == type;
    final button = InkWell(
      onTap: () {
        setState(() => _selectedFile = type);
        _loadSslFiles();
      },
      borderRadius: BorderRadius.circular(8),
      child: Container(
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: isSelected
              ? AppColors.accent.withValues(alpha: 0.1)
              : AppColors.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isSelected ? AppColors.accent : AppColors.border,
          ),
        ),
        child: Center(
          widthFactor: 1.0,
          child: Text(
            label,
            style: TextStyle(
              fontSize: AppTextSize.xs,
              color: isSelected ? AppColors.accent : AppColors.textSecondary,
              fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
            ),
          ),
        ),
      ),
    );

    if (tooltip != null) {
      return Tooltip(message: tooltip, child: button);
    }
    return button;
  }
}

class _LogTab extends ConsumerStatefulWidget {
  final SiteModel site;
  const _LogTab({required this.site});

  @override
  ConsumerState<_LogTab> createState() => _LogTabState();
}

class _LogTabState extends ConsumerState<_LogTab> {
  String _selectedLog = 'nginx_access';
  Map<String, String> _logs = {};
  bool _isLoading = true;

  /// Guards against a stale read overwriting a newer one: switching the log
  /// dropdown while a read is in flight used to paint the previous log's
  /// content under the new title.
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _refreshLogs();
  }

  /// Reads only the selected log, not all six.
  Future<void> _refreshLogs({String? logId}) async {
    final id = logId ?? _selectedLog;
    final generation = ++_loadGeneration;
    setState(() => _isLoading = true);
    final content = await ref
        .read(sitesProvider.notifier)
        .getLogContent(widget.site, id);
    if (!mounted || generation != _loadGeneration) return;
    setState(() {
      _logs = {..._logs, id: content};
      _isLoading = false;
    });
  }

  void _selectLog(String id) {
    if (id == _selectedLog) return;
    setState(() => _selectedLog = id);
    _refreshLogs(logId: id);
  }

  @override
  Widget build(BuildContext context) {
    // Installed webserver families come from the typed projection, so the Logs
    // tab never imports the Apps catalog. Matching stays case-insensitive.
    final availability = ref.watch(siteWebserverAvailabilityViewProvider);
    final hasNginx = availability.nginx;
    final hasApache = availability.apache;
    final hasCaddy = availability.caddy;

    final availableOptions = (hasNginx || hasApache || hasCaddy)
        ? siteLogOptions.where((opt) {
            if (opt.id.startsWith('nginx_') && hasNginx) return true;
            if (opt.id.startsWith('apache_') && hasApache) return true;
            if (opt.id.startsWith('caddy_') && hasCaddy) return true;
            return false;
          }).toList()
        : siteLogOptions;

    final effectiveLog = availableOptions.any((opt) => opt.id == _selectedLog)
        ? _selectedLog
        : (availableOptions.isNotEmpty
              ? availableOptions.first.id
              : _selectedLog);

    return Padding(
      padding: const EdgeInsets.all(24.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: _buildLogSelect(availableOptions, effectiveLog)),
              const SizedBox(width: 8),
              AppIconButton(
                icon: LucideIcons.refreshCw,
                onPressed: _refreshLogs,
                tooltip: 'Refresh Logs',
                color: AppColors.textSecondary,
                size: AppIconButtonSize.sm,
              ),
            ],
          ),
          const SizedBox(height: 16),
          Expanded(
            child: ConfigCodeEditor(
              key: ValueKey('$effectiveLog-${widget.site.domain}'),
              filePath: '$effectiveLog.log',
              content: _isLoading && !_logs.containsKey(effectiveLog)
                  ? 'Loading logs...'
                  : (_logs[effectiveLog] ?? 'No log data'),
              readOnly: true,
              showToolbar: true,
              onReload: _refreshLogs,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLogButton(String id, String label, bool isSelected) {
    return InkWell(
      onTap: () => _selectLog(id),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: isSelected
              ? AppColors.accent.withValues(alpha: 0.1)
              : AppColors.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isSelected ? AppColors.accent : AppColors.border,
          ),
        ),
        child: Center(
          widthFactor: 1.0,
          child: Text(
            label,
            style: TextStyle(
              fontSize: AppTextSize.xs,
              color: isSelected ? AppColors.accent : AppColors.textSecondary,
              fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLogSelect(
    List<({String id, String label})> options,
    String currentSelected,
  ) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (var i = 0; i < options.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            _buildLogButton(
              options[i].id,
              options[i].label,
              currentSelected == options[i].id,
            ),
          ],
        ],
      ),
    );
  }
}
