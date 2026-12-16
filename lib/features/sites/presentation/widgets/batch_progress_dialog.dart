import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_text_size.dart';
import '../../../../shared/widgets/app_button.dart';
import '../../../../shared/widgets/app_modal_header.dart';
import '../../../../shared/utils/modal_sizing.dart';
import '../../../../shared/utils/batch_models.dart';

/// Modal dialog showing live batch progress with a Cancel button. Cancel is
/// hidden once the batch reaches the finalizing phase.
class BatchProgressDialog extends StatefulWidget {
  final String title;
  final ValueListenable<BatchProgress> progress;
  final VoidCallback onCancel;

  const BatchProgressDialog({
    super.key,
    required this.title,
    required this.progress,
    required this.onCancel,
  });

  @override
  State<BatchProgressDialog> createState() => _BatchProgressDialogState();
}

class _BatchProgressDialogState extends State<BatchProgressDialog> {
  bool _cancelling = false;

  @override
  Widget build(BuildContext context) {
    final dims = modalDimensions(context, ModalSize.sm);
    return Dialog(
      backgroundColor: AppColors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      insetPadding: dims.insetPadding,
      child: SizedBox(
        width: dims.width,
        child: ValueListenableBuilder<BatchProgress>(
          valueListenable: widget.progress,
          builder: (context, p, _) {
            final isFinalizing = p.phase == BatchPhase.finalizing;
            final percent = (p.fraction * 100).clamp(0, 100).toStringAsFixed(0);
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AppModalHeader(
                  icon: LucideIcons.layers,
                  title: widget.title,
                  subtitle: isFinalizing
                      ? 'Finalizing operations…'
                      : 'Processing batch operations…',
                ),
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: isFinalizing ? null : p.fraction,
                          minHeight: 8,
                          backgroundColor: AppColors.background,
                          valueColor: const AlwaysStoppedAnimation(
                            AppColors.primary,
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        isFinalizing
                            ? 'Updating hosts & restarting webservers…'
                            : '${p.current} / ${p.total}  ($percent%)',
                        style: const TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: AppTextSize.xs,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (!isFinalizing && p.currentLabel.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          p.currentLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: AppColors.textMuted,
                            fontSize: AppTextSize.xs,
                          ),
                        ),
                      ],
                      const SizedBox(height: 20),
                      if (!isFinalizing)
                        Align(
                          alignment: Alignment.centerRight,
                          child: AppButton(
                            label: _cancelling ? 'Cancelling…' : 'Cancel',
                            style: AppButtonStyle.danger,
                            isLoading: _cancelling,
                            onPressed: _cancelling
                                ? null
                                : () {
                                    setState(() => _cancelling = true);
                                    widget.onCancel();
                                  },
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
