import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/services/log_service.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_text_size.dart';
import '../../../../shared/widgets/app_button.dart';
import '../../../../shared/widgets/app_icon_button.dart';
import '../../../../shared/widgets/app_modal_header.dart';
import '../../../../shared/utils/app_dialogs.dart';
import '../../../../shared/utils/modal_sizing.dart';
import '../../domain/app_model.dart';
import '../../domain/pyenv.dart';
import '../providers/apps_controller.dart';

class PyenvManageModal extends ConsumerStatefulWidget {
  final AppModel app;
  final VoidCallback onClose;

  const PyenvManageModal({super.key, required this.app, required this.onClose});

  @override
  ConsumerState<PyenvManageModal> createState() => _PyenvManageModalState();
}

class _PyenvManageModalState extends ConsumerState<PyenvManageModal> {
  String? _installingVersion;
  List<String> _installableVersions = [];
  bool _isLoadingVersions = false;
  String? _versionsError;

  @override
  void initState() {
    super.initState();
    _loadInstallableVersions();
  }

  Future<void> _loadInstallableVersions() async {
    setState(() {
      _isLoadingVersions = true;
      _versionsError = null;
    });
    try {
      final versions = await ref
          .read(appCatalogControllerProvider)
          .getInstallablePyenvVersions();
      if (!mounted) return;
      setState(() {
        _installableVersions = versions;
        _isLoadingVersions = false;
      });
    } catch (e) {
      if (!mounted) return;
      ref
          .read(logServiceProvider)
          .error('Failed to load installable Python versions: $e');
      setState(() {
        _versionsError = e.toString();
        _isLoadingVersions = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final stateAsync = ref.watch(appPyenvStateProvider);
    final dims = modalDimensions(context, ModalSize.lg);

    return Container(
      width: dims.width,
      height: dims.height,
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.5),
            blurRadius: 30,
            offset: const Offset(0, 15),
          ),
        ],
      ),
      child: Column(
        children: [
          _buildHeader(),
          Expanded(
            child: Row(
              children: [
                // Left: Installed Versions
                Expanded(
                  flex: 1,
                  child: Container(
                    decoration: const BoxDecoration(
                      border: Border(
                        right: BorderSide(color: AppColors.border),
                      ),
                    ),
                    child: _buildInstalledSection(stateAsync),
                  ),
                ),
                // Right: Installable Versions
                Expanded(
                  flex: 1,
                  child: _buildInstallableSection(
                    stateAsync.value?.installedVersions ?? [],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader() {
    return AppModalHeader(
      icon: LucideIcons.terminal,
      title: 'Python Version Management',
      subtitle: 'Powered by pyenv-win',
      onClose: widget.onClose,
    );
  }

  Widget _buildInstalledSection(AsyncValue<AppPyenvState> stateAsync) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.all(16),
          child: Text(
            'INSTALLED VERSIONS',
            style: TextStyle(
              fontSize: AppTextSize.xs,
              fontWeight: FontWeight.bold,
              color: AppColors.textMuted,
              letterSpacing: 1,
            ),
          ),
        ),
        Expanded(
          child: stateAsync.when(
            data: (state) {
              if (state.installedVersions.isEmpty) {
                return const Center(
                  child: Text(
                    'No versions installed',
                    style: TextStyle(
                      color: AppColors.textMuted,
                      fontSize: AppTextSize.xs,
                    ),
                  ),
                );
              }
              return ListView.builder(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                itemCount: state.installedVersions.length,
                itemBuilder: (context, index) {
                  final v = state.installedVersions[index];
                  final isActive = v == state.activeVersion;
                  return _buildVersionTile(
                    v,
                    isInstalled: true,
                    isActive: isActive,
                  );
                },
              );
            },
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => _buildErrorState(
              title: 'Failed to load installed versions',
              message: e.toString(),
              onRetry: () => ref.invalidate(appPyenvStateProvider),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildInstallableSection(List<String> installedVersions) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              // Expanded rather than a bare Text: at the narrowest window the
              // label and the refresh button together are a few pixels wider
              // than the column, and a bare Text cannot give any back.
              const Expanded(
                child: Text(
                  'AVAILABLE TO INSTALL',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSize.xs,
                    fontWeight: FontWeight.bold,
                    color: AppColors.textMuted,
                    letterSpacing: 1,
                  ),
                ),
              ),
              if (_isLoadingVersions)
                const SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                AppIconButton(
                  icon: Icons.refresh,
                  onPressed: _loadInstallableVersions,
                  tooltip: 'Reload versions',
                  color: AppColors.textMuted,
                ),
            ],
          ),
        ),
        Expanded(
          child: _versionsError != null
              ? _buildErrorState(
                  title: 'Failed to load versions',
                  message: _versionsError!,
                  onRetry: _loadInstallableVersions,
                )
              : _isLoadingVersions && _installableVersions.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : _installableVersions.isEmpty
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(16),
                    child: Text(
                      'No versions available to install',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: AppColors.textMuted,
                        fontSize: AppTextSize.xs,
                      ),
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  itemCount: _installableVersions.length,
                  itemBuilder: (context, index) {
                    final v = _installableVersions[index];
                    final isAlreadyInstalled = installedVersions.contains(v);
                    return _buildVersionTile(
                      v,
                      isInstalled: false,
                      isAlreadyInstalled: isAlreadyInstalled,
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildErrorState({
    required String title,
    required String message,
    required VoidCallback onRetry,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.error_outline_rounded,
              size: 48,
              color: AppColors.error.withValues(alpha: 0.7),
            ),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: AppTextSize.xs,
                fontWeight: FontWeight.w600,
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 8),
            Flexible(
              child: SingleChildScrollView(
                child: Text(
                  message,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: AppTextSize.xs,
                    color: AppColors.textMuted,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            AppButton(
              onPressed: onRetry,
              style: AppButtonStyle.outline,
              label: 'Retry',
              icon: const Icon(Icons.refresh, size: 16),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildVersionTile(
    String version, {
    required bool isInstalled,
    bool isActive = false,
    bool isAlreadyInstalled = false,
  }) {
    final isInstalling = _installingVersion == version;

    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      decoration: BoxDecoration(
        color: AppColors.surfaceLight,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border, width: 0.5),
      ),
      child: ListTile(
        dense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
        title: Text(
          version,
          style: const TextStyle(
            fontSize: AppTextSize.xs,
            fontWeight: FontWeight.w500,
            color: AppColors.textPrimary,
          ),
        ),
        trailing: isInstalling
            ? const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isInstalled) ...[
                    if (isActive)
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 12),
                        child: Icon(
                          Icons.verified_rounded,
                          size: 16,
                          color: AppColors.success,
                        ),
                      )
                    else
                      AppIconButton(
                        icon: Icons.check_circle_outline,
                        onPressed: () => _setGlobal(version),
                        tooltip: 'Set as Global',
                        color: AppColors.textMuted,
                      ),
                    AppIconButton(
                      icon: Icons.delete_outline,
                      onPressed: () => _uninstall(version),
                      tooltip: 'Uninstall',
                      color: AppColors.error,
                    ),
                  ] else if (!isAlreadyInstalled)
                    AppIconButton(
                      icon: Icons.download,
                      onPressed: () => _install(version),
                      tooltip: 'Install',
                      color: AppColors.success,
                    )
                  else
                    const Padding(
                      padding: EdgeInsets.all(8.0),
                      child: Icon(
                        Icons.check,
                        size: 16,
                        color: AppColors.textMuted,
                      ),
                    ),
                ],
              ),
      ),
    );
  }

  Future<void> _install(String version) async {
    setState(() => _installingVersion = version);
    try {
      final outcome = await ref
          .read(appCatalogControllerProvider)
          .installPyenvVersion(
            version,
            canAsk: () => mounted,
            askPermission: (prompt) => AppDialogs.showPermissionRequest(
              context,
              title: prompt.title,
              message: prompt.message,
              command: prompt.command,
            ),
            onProgress: (progress) {
              if (!mounted) return;
              switch (progress.status) {
                case AppPyenvInstallStatus.succeeded:
                  AppDialogs.showToast(context, progress.message);
                case AppPyenvInstallStatus.failed:
                  AppDialogs.showError(
                    context,
                    title: 'Could not install build libraries',
                    message: progress.message,
                  );
                case AppPyenvInstallStatus.starting:
                  break;
              }
            },
          );
      // `null`: the dialog was disposed before it could ask, or `false`: the
      // user declined the optional build libraries. Neither installs Python and
      // neither is an error. Only a completed install toasts.
      if (outcome != true || !mounted) return;
      AppDialogs.showToast(context, 'Python $version installed successfully');
    } catch (e) {
      if (mounted) {
        AppDialogs.showError(
          context,
          title: 'Python $version install failed',
          message: '$e',
        );
      }
    } finally {
      if (mounted) setState(() => _installingVersion = null);
    }
  }

  Future<void> _uninstall(String version) async {
    try {
      await ref
          .read(appCatalogControllerProvider)
          .uninstallPyenvVersion(version);
    } catch (e) {
      if (mounted) {
        AppDialogs.showError(context, title: 'Uninstall failed', message: '$e');
      }
    }
  }

  Future<void> _setGlobal(String version) async {
    try {
      await ref
          .read(appCatalogControllerProvider)
          .setGlobalPyenvVersion(version);
      if (mounted) {
        AppDialogs.showToast(context, 'Set Python $version as global');
      }
    } catch (e) {
      if (mounted) {
        AppDialogs.showError(
          context,
          title: 'Could not set the global version',
          message: '$e',
        );
      }
    }
  }
}
