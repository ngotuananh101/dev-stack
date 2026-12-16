import 'package:dev_stack/core/theme/app_text_size.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_colors.dart';
import '../providers/redis_controller.dart';
import '../../../apps/domain/app_model.dart';

import 'package:dev_stack/shared/utils/app_dialogs.dart';
import 'package:dev_stack/core/services/log_service.dart';
import 'package:dev_stack/shared/widgets/app_button.dart';
import 'package:dev_stack/shared/widgets/app_modal_header.dart';
import 'package:dev_stack/shared/widgets/app_text_field.dart';
import 'package:dev_stack/shared/utils/modal_sizing.dart';

class AddRedisKeyModal extends ConsumerStatefulWidget {
  final AppModel engine;
  final int dbIndex;
  final VoidCallback onClose;
  final String? initialKey;
  final String? initialValue;
  final String? initialType;
  final int? initialTtl;

  const AddRedisKeyModal({
    super.key,
    required this.engine,
    required this.dbIndex,
    required this.onClose,
    this.initialKey,
    this.initialValue,
    this.initialType,
    this.initialTtl,
  });

  @override
  ConsumerState<AddRedisKeyModal> createState() => _AddRedisKeyModalState();
}

class _AddRedisKeyModalState extends ConsumerState<AddRedisKeyModal> {
  final _formKey = GlobalKey<FormState>();
  final _keyController = TextEditingController();
  final _valueController = TextEditingController();
  final _ttlController = TextEditingController();
  bool _isAdding = false;
  bool _valueEdited = false;
  late final String _type;
  bool get isEdit => widget.initialKey != null;
  bool get _isReadOnly => isEdit && _type != 'string';

  @override
  void initState() {
    super.initState();
    _type = widget.initialType ?? 'string';
    _keyController.text = widget.initialKey ?? '';
    _valueController.text = widget.initialValue ?? '';
    if (widget.initialTtl != null && widget.initialTtl! > 0) {
      _ttlController.text = widget.initialTtl.toString();
    }

    if (isEdit) {
      _fetchFullValue();
    }
  }

  Future<void> _fetchFullValue() async {
    try {
      final fullValue = await ref
          .read(redisProvider.notifier)
          .preview(widget.engine, widget.dbIndex, widget.initialKey!, _type);
      if (mounted && !_valueEdited && fullValue.isNotEmpty) {
        _valueController.text = fullValue;
      }
    } catch (e) {
      AppLogger.error('Error fetching full value: $e');
    }
  }

  @override
  void dispose() {
    _keyController.dispose();
    _valueController.dispose();
    _ttlController.dispose();
    super.dispose();
  }

  Future<void> _handleSave() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() => _isAdding = true);
    try {
      final key = _keyController.text.trim();

      // Check if key exists only when adding new key
      if (!isEdit) {
        final exists = await ref
            .read(redisProvider.notifier)
            .checkKeyExists(widget.engine, widget.dbIndex, key);

        if (exists) {
          if (mounted) {
            AppDialogs.showError(
              context,
              title: 'Key Already Exists',
              message:
                  'The key "$key" already exists in DB${widget.dbIndex}. Please use a different name or edit the existing key.',
            );
          }
          setState(() => _isAdding = false);
          return;
        }
      }

      await ref
          .read(redisProvider.notifier)
          .setKey(
            widget.engine,
            widget.dbIndex,
            key,
            _valueController.text,
            ttl: int.tryParse(_ttlController.text.trim()),
          );
      widget.onClose();
    } catch (e) {
      if (mounted) {
        AppDialogs.showError(
          context,
          title: 'Could not add the key',
          message: '$e',
        );
      }
    } finally {
      if (mounted) setState(() => _isAdding = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Container(
        width: modalDimensions(context, ModalSize.md).width,
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.border),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.2),
              blurRadius: 20,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header
            AppModalHeader(
              icon: LucideIcons.key,
              title: isEdit
                  ? 'Edit Redis Key (DB${widget.dbIndex})'
                  : 'Add Redis Key (DB${widget.dbIndex})',
              subtitle: isEdit
                  ? 'Update existing key-value pair'
                  : 'Set a new key-value pair in Redis',
              onClose: widget.onClose,
            ),

            // Content
            Padding(
              padding: const EdgeInsets.all(24),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildLabel('Key Name'),
                    AppTextField(
                      controller: _keyController,
                      hint: 'e.g. user:123:session',
                      enabled: !isEdit,
                      validator: (value) {
                        if (value == null || value.isEmpty) {
                          return 'Please enter a key name';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 20),
                    _buildLabel(
                      _isReadOnly
                          ? 'Value (Read Only - $_type)'
                          : 'Value (String)',
                    ),
                    AppTextField(
                      controller: _valueController,
                      onChanged: (_) => _valueEdited = true,
                      hint: 'Enter string value',
                      maxLines: 8,
                      enabled: !_isReadOnly,
                      validator: (value) {
                        if (!_isReadOnly && (value == null || value.isEmpty)) {
                          return 'Please enter a value';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 20),
                    _buildLabel('Term of Validity (Seconds, Optional)'),
                    AppTextField(
                      controller: _ttlController,
                      hint: 'e.g. 3600 (empty for No limit)',
                      validator: (value) {
                        if (value != null &&
                            value.isNotEmpty &&
                            int.tryParse(value) == null) {
                          return 'Please enter a valid number';
                        }
                        return null;
                      },
                    ),
                  ],
                ),
              ),
            ),
            const Divider(color: AppColors.border, height: 1),

            // Footer
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: 24.0,
                vertical: 12.0,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  AppButton(
                    label: 'Cancel',
                    onPressed: widget.onClose,
                    style: AppButtonStyle.ghost,
                  ),
                  const SizedBox(width: 12),
                  if (!_isReadOnly)
                    AppButton(
                      label: isEdit ? 'Update Key' : 'Add Key',
                      onPressed: _isAdding ? null : _handleSave,
                      style: AppButtonStyle.success,
                      isLoading: _isAdding,
                      icon: const Icon(LucideIcons.save, size: 16),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLabel(String label) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        label,
        style: const TextStyle(
          color: AppColors.textSecondary,
          fontSize: AppTextSize.xs,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
