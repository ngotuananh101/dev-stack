import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'app_button.dart';
import 'app_text_field.dart';

class AppBrowseButton extends StatelessWidget {
  const AppBrowseButton({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => AppButton(
    label: 'Browse',
    icon: const Icon(LucideIcons.folderOpen, size: 14),
    style: AppButtonStyle.secondary,
    height: AppTextField.iconFieldHeight(context),
    onPressed: onPressed,
  );
}
