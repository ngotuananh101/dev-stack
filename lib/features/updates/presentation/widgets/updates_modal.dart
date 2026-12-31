import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_text_size.dart';
import '../../../../shared/utils/app_dialogs.dart';
import '../../../../shared/utils/modal_sizing.dart';
import '../../../../shared/widgets/app_button.dart';
import '../../../../shared/widgets/app_modal_header.dart';
import '../../domain/release.dart';
import '../providers/updates_controller.dart';

class UpdatesModal extends ConsumerStatefulWidget {
  const UpdatesModal({super.key});

  @override
  ConsumerState<UpdatesModal> createState() => _UpdatesModalState();
}

class _UpdatesModalState extends ConsumerState<UpdatesModal> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(ref.read(updatesControllerProvider.notifier).checkManually());
    });
  }

  @override
  Widget build(BuildContext context) {
    final dims = modalDimensions(context, ModalSize.md);
    final target = ref.watch(updateTargetProvider);
    final result = ref.watch(updatesControllerProvider);
    final controller = ref.read(updatesControllerProvider.notifier);
    final release = result?.available;
    final (message, color) = switch (result?.status) {
      null => ('Checking for updates…', AppColors.textSecondary),
      UpdateStatus.available => (
        'Version ${release!.version} is available',
        AppColors.success,
      ),
      UpdateStatus.current => ('You’re up to date.', AppColors.success),
      UpdateStatus.invalid => (
        'Could not verify the release.',
        AppColors.error,
      ),
      UpdateStatus.offline => ('Could not reach GitHub.', AppColors.warning),
      UpdateStatus.unsupported => (
        'No compatible stable release was found.',
        AppColors.warning,
      ),
    };
    return Dialog(
      backgroundColor: AppColors.surface,
      insetPadding: dims.insetPadding,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.border),
      ),
      child: SizedBox(
        width: dims.width,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppModalHeader(
              icon: LucideIcons.arrowUpCircle,
              title: 'Software Updates',
              subtitle: 'Installed version: ${target.installed}',
              onClose: () => Navigator.pop(context),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      message,
                      style: TextStyle(
                        color: color,
                        fontWeight: FontWeight.w600,
                        fontSize: AppTextSize.sm,
                      ),
                    ),
                    if (release != null) ...[
                      if (release.notes.trim().isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Text(
                          release.notes,
                          style: const TextStyle(
                            color: AppColors.textSecondary,
                            fontSize: AppTextSize.xs,
                          ),
                        ),
                      ],
                      const SizedBox(height: 20),
                      const Text(
                        'Packages · SHA-256 from signed manifest',
                        style: TextStyle(
                          color: AppColors.textDimmed,
                          fontSize: AppTextSize.xs,
                        ),
                      ),
                      for (final asset in release.assets)
                        if (asset.platform == target.platform)
                          _package(asset),
                    ],
                  ],
                ),
              ),
            ),
            const Divider(height: 1, color: AppColors.border),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 10,
                runSpacing: 8,
                children: [
                  AppButton(
                    label: 'Check Again',
                    icon: const Icon(LucideIcons.refreshCw, size: 14),
                    isLoading: result == null,
                    onPressed: result == null ? null : controller.checkManually,
                    style: AppButtonStyle.outline,
                  ),
                  if (release != null)
                    AppButton(
                      label: 'View on GitHub',
                      icon: const Icon(LucideIcons.externalLink, size: 14),
                      onPressed: () async {
                        final opened = await controller.openRelease();
                        if (!opened && context.mounted) {
                          await AppDialogs.showError(
                            context,
                            title: 'Could not open browser',
                            message: 'Open the release page on GitHub in your browser.',
                          );
                        }
                      },
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _package(ReleaseAsset asset) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          children: [
            Text(
              asset.name,
              style: const TextStyle(
                fontSize: AppTextSize.xs,
                color: AppColors.textPrimary,
              ),
            ),
            Text(
              '${(asset.size / (1024 * 1024)).toStringAsFixed(1)} MiB',
              style: const TextStyle(
                fontSize: AppTextSize.xs,
                color: AppColors.textDimmed,
              ),
            ),
          ],
        ),
        SelectableText(
          asset.sha256,
          style: const TextStyle(
            fontFamily: 'monospace',
            fontSize: AppTextSize.xxs,
            color: AppColors.textDimmed,
          ),
        ),
      ],
    ),
  );
}
