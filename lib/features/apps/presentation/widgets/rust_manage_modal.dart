import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_text_size.dart';
import '../../../../shared/utils/app_dialogs.dart';
import '../../../../shared/utils/modal_sizing.dart';
import '../../../../shared/widgets/app_button.dart';
import '../../../../shared/widgets/app_icon_button.dart';
import '../../../../shared/widgets/app_modal_header.dart';
import '../../../../shared/widgets/app_text_field.dart';
import '../../domain/app_model.dart';
import '../../domain/rust.dart';
import '../providers/apps_controller.dart';

class RustManageModal extends ConsumerStatefulWidget {
  const RustManageModal({super.key, required this.app, required this.onClose});
  final AppModel app;
  final VoidCallback onClose;

  @override
  ConsumerState<RustManageModal> createState() => _RustManageModalState();
}

class _RustManageModalState extends ConsumerState<RustManageModal> {
  final _version = TextEditingController();
  final _package = TextEditingController();
  final _target = TextEditingController();
  String? _working;

  @override
  void dispose() {
    _version.dispose();
    _package.dispose();
    _target.dispose();
    super.dispose();
  }

  void _refresh() => ref.invalidate(appRustStateProvider(widget.app));

  Future<void> _change(RustAction action, String name) async {
    if (_working != null) return;
    final removing = const {
      RustAction.remove,
      RustAction.removeTarget,
      RustAction.removeComponent,
      RustAction.removePackage,
    }.contains(action);
    if (removing || action == RustAction.installPackage) {
      var confirmed = false;
      await AppDialogs.showConfirm(
        context: context,
        title: removing ? 'Remove $name?' : 'Install $name?',
        text: removing
            ? 'This will remove $name from the managed Rust installation.'
            : 'Cargo builds can run third-party code with your permissions. Only install packages you trust.',
        confirmBtnText: removing ? 'REMOVE' : 'INSTALL',
        onConfirm: () => confirmed = true,
      );
      if (!mounted || !confirmed) return;
    }
    setState(() => _working = name);
    try {
      await ref
          .read(appRustControllerProvider)
          .change(widget.app, action, name);
      if (!mounted) return;
      if (action == RustAction.installPackage) _package.clear();
      if (action == RustAction.install) _version.clear();
    } catch (error) {
      if (mounted) {
        await AppDialogs.showError(
          context,
          title: 'Rust operation failed',
          message: error.toString(),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _working = null);
        // Even a failed verification may have changed the installed components.
        _refresh();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = modalDimensions(context, ModalSize.lg);
    final state = ref.watch(appRustStateProvider(widget.app));
    final busy = _working != null;
    return PopScope(
      canPop: !busy,
      child: DefaultTabController(
        length: 4,
        child: Container(
          width: size.width,
          height: size.height,
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            children: [
              AppModalHeader(
                icon: Icons.code,
                title: 'Rust toolchains',
                subtitle: busy
                    ? 'Working on $_working…'
                    : state.value == null
                    ? 'rustup'
                    : 'Default: ${state.value!.current} · rustc ${widget.app.installedVersion ?? '—'}',
                actions: [
                  AppIconButton(
                    icon: Icons.refresh_rounded,
                    tooltip: 'Refresh Rust',
                    onPressed: busy || state.isLoading ? null : _refresh,
                  ),
                ],
                onClose: busy ? null : widget.onClose,
              ),
              const TabBar(
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                tabs: [
                  Tab(text: 'Toolchains'),
                  Tab(text: 'Components'),
                  Tab(text: 'Targets'),
                  Tab(text: 'Cargo'),
                ],
              ),
              if (busy) const LinearProgressIndicator(minHeight: 2),
              Expanded(
                child: AbsorbPointer(
                  absorbing: busy,
                  child: state.when(
                    skipLoadingOnRefresh: false,
                    loading: () =>
                        const Center(child: CircularProgressIndicator()),
                    error: (error, _) => Center(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Could not read Rust toolchains.\n$error',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: AppColors.error,
                                fontSize: AppTextSize.xs,
                              ),
                            ),
                            const SizedBox(height: 12),
                            AppButton(label: 'Retry', onPressed: _refresh),
                          ],
                        ),
                      ),
                    ),
                    data: (data) => TabBarView(
                      children: [
                        _toolchains(data),
                        _options(data.components, targets: false),
                        _options(data.targets, targets: true),
                        _packages(data),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _input(TextEditingController input, String hint, RustAction action) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Row(
          children: [
            Expanded(
              child: AppTextField(controller: input, hint: hint),
            ),
            const SizedBox(width: 12),
            ValueListenableBuilder(
              valueListenable: input,
              builder: (context, value, _) => AppButton(
                label: 'Install',
                icon: const Icon(Icons.add, size: 14),
                onPressed: value.text.trim().isEmpty
                    ? null
                    : () => _change(action, value.text.trim()),
              ),
            ),
          ],
        ),
      );

  Widget _toolchains(RustState data) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      _input(_version, 'Exact version, e.g. 1.85.0', RustAction.install),
      for (final name in {...data.toolchains, 'stable', 'beta', 'nightly'})
        if (data.toolchains.contains(name))
          _row(name, name == data.current ? 'Default' : 'Installed', [
            if (name != data.current)
              _action(
                name,
                'Make $name default',
                Icons.star_border_rounded,
                RustAction.use,
              ),
            _action(
              name,
              'Update $name',
              Icons.refresh_rounded,
              RustAction.update,
            ),
            if (name != data.current) _remove(name, RustAction.remove),
          ])
        else
          _row(name, 'Available', [_install(name, RustAction.install)]),
    ],
  );

  Widget _options(Map<String, bool> options, {required bool targets}) {
    final add = targets ? RustAction.addTarget : RustAction.addComponent;
    final remove = targets
        ? RustAction.removeTarget
        : RustAction.removeComponent;
    final filter = targets ? _target.text.trim().toLowerCase() : '';
    final names =
        options.keys
            .where((name) => name.toLowerCase().contains(filter))
            .toList()
          ..sort(
            (a, b) => options[a] == options[b]
                ? a.compareTo(b)
                : options[a]!
                ? -1
                : 1,
          );
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          if (targets)
            AppTextField(
              controller: _target,
              hint: 'Filter targets',
              prefixIcon: Icons.search,
              onChanged: (_) => setState(() {}),
            ),
          Expanded(
            child: names.isEmpty
                ? const Center(child: Text('No matches'))
                : ListView.builder(
                    itemCount: names.length,
                    itemBuilder: (context, index) {
                      final name = names[index];
                      final installed = options[name]!;
                      final required = ref
                          .read(appRustControllerProvider)
                          .isRequired(remove, name);
                      return _row(
                        name,
                        !installed
                            ? 'Available'
                            : required
                            ? 'Required'
                            : 'Installed',
                        [
                          if (!installed)
                            _install(name, add)
                          else if (!required)
                            _remove(name, remove),
                        ],
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _packages(RustState data) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      _input(
        _package,
        'Cargo package, e.g. ripgrep',
        RustAction.installPackage,
      ),
      if (data.packages.isEmpty)
        const Center(child: Text('No Cargo packages installed.')),
      for (final entry in data.packages.entries)
        _row(entry.key, 'v${entry.value}', [
          _remove(entry.key, RustAction.removePackage),
        ]),
    ],
  );

  Widget _row(String name, String status, List<Widget> actions) => Container(
    padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
    decoration: const BoxDecoration(
      border: Border(bottom: BorderSide(color: AppColors.border)),
    ),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name,
                style: const TextStyle(
                  fontSize: AppTextSize.xs,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
              Text(
                status,
                style: TextStyle(
                  fontSize: AppTextSize.xs,
                  color: status == 'Default'
                      ? AppColors.success
                      : AppColors.textMuted,
                ),
              ),
            ],
          ),
        ),
        ...actions,
      ],
    ),
  );

  Widget _install(String name, RustAction action) => _action(
    name,
    'Install $name',
    Icons.file_download_outlined,
    action,
    AppColors.success,
  );
  Widget _remove(String name, RustAction action) => _action(
    name,
    'Remove $name',
    Icons.delete_outline_rounded,
    action,
    AppColors.error,
  );
  Widget _action(
    String name,
    String tooltip,
    IconData icon,
    RustAction action, [
    Color? color,
  ]) => AppIconButton(
    tooltip: tooltip,
    icon: icon,
    color: color,
    onPressed: _working == null ? () => _change(action, name) : null,
  );
}
