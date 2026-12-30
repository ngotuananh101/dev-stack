import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:dev_stack/core/services/directory_picker.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_text_size.dart';
import '../../../../shared/utils/app_dialogs.dart';
import '../../../shared/widgets/app_button.dart';
import '../../../shared/widgets/page_toolbar.dart';
import 'widgets/site_table.dart';
import '../domain/site_model.dart';
import '../../../../shared/utils/batch_models.dart';
import 'providers/sites_controller.dart';
import 'widgets/add_site_modal.dart';
import 'widgets/edit_site_modal.dart';
import 'widgets/batch_progress_dialog.dart';

class SitesPage extends ConsumerStatefulWidget {
  const SitesPage({super.key});

  @override
  ConsumerState<SitesPage> createState() => _SitesPageState();
}

class _SitesPageState extends ConsumerState<SitesPage> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  final Set<int> _selectedSiteIds = {};

  @override
  void initState() {
    super.initState();
    _searchController.addListener(() {
      setState(() {
        _searchQuery = _searchController.text.toLowerCase();
      });
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _showSiteDialog([SiteModel? site]) {
    showDialog(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.5),
      builder: (context) => Center(
        child: site != null
            ? EditSiteModal(
                site: site,
                onClose: () => Navigator.of(context).pop(),
              )
            : AddSiteModal(onClose: () => Navigator.of(context).pop()),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: Column(
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(24.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildHeader(),
                  const SizedBox(height: 16),
                  Expanded(child: _buildContent()),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader() {
    return PageToolbar(
      actions: [
        AppButton(
          label: 'Add Site',
          icon: const Icon(LucideIcons.plus, size: 16),
          style: AppButtonStyle.success,
          onPressed: () => _showSiteDialog(),
        ),
        AppButton(
          label: 'Batch Create',
          style: AppButtonStyle.outline,
          icon: const Icon(LucideIcons.folderPlus, size: 16),
          onPressed: () => _handleBatchCreateSites(),
        ),
        if (_selectedSiteIds.isNotEmpty)
          AppButton(
            label: 'Delete (${_selectedSiteIds.length})',
            style: AppButtonStyle.danger,
            icon: const Icon(LucideIcons.trash2, size: 16),
            onPressed: () => _handleBulkDelete(),
          ),
      ],
      searchField: _buildSearchField(),
    );
  }

  Widget _buildSearchField() {
    // The PageToolbar around this field decides its width, so the field just
    // fills what it is given.
    return TextField(
      controller: _searchController,
      style: const TextStyle(
        color: AppColors.textPrimary,
        fontSize: AppTextSize.xs,
      ),
      decoration: InputDecoration(
        hintText: 'Search sites...',
        hintStyle: const TextStyle(
          color: AppColors.textPlaceholder,
          fontSize: AppTextSize.xs,
        ),
        prefixIcon: const Icon(
          LucideIcons.search,
          size: 14,
          color: AppColors.textMuted,
        ),
        filled: true,
        fillColor: AppColors.surface,
        isDense: true,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: AppColors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: AppColors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: AppColors.primary),
        ),
        contentPadding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
      ),
    );
  }

  Widget _buildContent() {
    final sitesAsync = ref.watch(sitesProvider);

    return sitesAsync.when(
      data: (sites) {
        final filteredSites = sites.where((site) {
          return site.domain.toLowerCase().contains(_searchQuery) ||
              site.rootDir.toLowerCase().contains(_searchQuery) ||
              (site.proxyTarget?.toLowerCase().contains(_searchQuery) ?? false);
        }).toList();

        return SiteTable(
          key: ValueKey(_searchQuery),
          sites: filteredSites,
          selectedIds: _selectedSiteIds,
          onEdit: (site) => _showSiteDialog(site),
          onToggleSelection: (id) {
            setState(() {
              if (_selectedSiteIds.contains(id)) {
                _selectedSiteIds.remove(id);
              } else {
                _selectedSiteIds.add(id);
              }
            });
          },
          onToggleAll: (isSelected) {
            setState(() {
              if (isSelected) {
                _selectedSiteIds.addAll(filteredSites.map((s) => s.id));
              } else {
                _selectedSiteIds.clear();
              }
            });
          },
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: Text('Error loading sites: $e')),
    );
  }

  Future<void> _handleBulkDelete() async {
    if (_selectedSiteIds.isEmpty) return;

    final count = _selectedSiteIds.length;
    await AppDialogs.showConfirm(
      context: context,
      title: 'Bulk Delete Sites',
      text:
          'Are you sure you want to delete $count selected sites? This action cannot be undone.',
      confirmBtnText: 'DELETE ALL',
      onConfirm: () async {
        // The page may have been disposed while the confirmation was open.
        if (!mounted) return;
        final idsToDelete = _selectedSiteIds.toList();
        await _runBatch(
          title: 'Deleting Sites',
          total: idsToDelete.length,
          run: (onProgress, token) => ref
              .read(sitesProvider.notifier)
              .deleteSitesBatch(
                idsToDelete,
                onProgress: onProgress,
                cancel: token,
              ),
          summary: (result) {
            var text = 'Deleted ${result.succeeded} sites.';
            if (result.failed.isNotEmpty) {
              text += ' Failed: ${result.failed.length}.';
            }
            if (result.cancelled) text += ' (Cancelled)';
            return ('Bulk delete finished. $text', 'Deleted');
          },
        );
      },
    );
  }

  Future<void> _handleBatchCreateSites() async {
    // The template is a snapshot taken before the picker, like the settings
    // value the flow used to read: a later Settings change cannot rewrite the
    // confirmation the user already sees.
    final template = ref.read(siteTemplateViewProvider).value;
    if (template == null) return;

    final path = await pickLocalDirectory();
    // The page can be disposed while the native picker is open; touching `ref`
    // afterwards would read a disposed container.
    if (!mounted) return;
    if (path == null) return;

    final folders = ref.read(sitesProvider.notifier).listDirectSubfolders(path);

    if (folders.isEmpty) {
      if (mounted) {
        AppDialogs.showError(
          context,
          title: 'No subfolders found',
          message:
              'The selected directory has no subfolders to create sites from.',
        );
      }
      return;
    }

    if (mounted) {
      await AppDialogs.showConfirm(
        context: context,
        title: 'Batch Create Sites',
        text:
            'Found ${folders.length} folders. Do you want to create sites for all of them using template "$template"?',
        confirmBtnText: 'CREATE ALL',
        onConfirm: () async {
          // The page may have been disposed while the confirmation was open.
          if (!mounted) return;
          // Read the notifier at confirmation, not before the picker: an
          // auto-disposed list can be recreated between the two awaits, and
          // the confirmation must act on the live instance.
          await _runBatch(
            title: 'Creating Sites',
            total: folders.length,
            run: (onProgress, token) => ref
                .read(sitesProvider.notifier)
                .createSitesFromFolders(
                  folders: folders,
                  template: template,
                  onProgress: onProgress,
                  cancel: token,
                ),
            summary: (result) {
              var message = 'Created ${result.succeeded} sites.';
              if (result.skipped > 0) {
                message += ' Skipped ${result.skipped} existing/invalid.';
              }
              if (result.failed.isNotEmpty) {
                message += ' Failed: ${result.failed.length}.';
              }
              if (result.cancelled) message += ' (Cancelled)';
              return ('Batch creation finished. $message', null);
            },
          );
        },
      );
    }
  }

  /// Runs one batch mutation behind its progress dialog.
  ///
  /// The progress route is pushed explicitly on the navigator captured at
  /// start, so cleanup closes exactly that route and can never pop an
  /// unrelated one the user navigated to while the batch ran. Cleanup runs on
  /// success, failure and unmount alike; the notifier is disposed only after
  /// the progress route stopped using it. The result's effect on this page
  /// (selection, toast) applies only while the page is still mounted.
  Future<void> _runBatch({
    required String title,
    required int total,
    required Future<BatchResult> Function(
      void Function(BatchProgress) onProgress,
      CancelToken token,
    )
    run,
    required (String, String?) Function(BatchResult result) summary,
  }) async {
    final navigator = Navigator.of(context);
    final progress = ValueNotifier<BatchProgress>(
      BatchProgress(
        current: 0,
        total: total,
        currentLabel: '',
        phase: BatchPhase.processing,
      ),
    );
    final token = CancelToken();

    final route = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => BatchProgressDialog(
        title: title,
        progress: progress,
        onCancel: token.cancel,
      ),
    );
    navigator.push(route);

    try {
      final result = await run((p) {
        // A late workflow event must not write through a disposed notifier.
        if (!mounted) return;
        progress.value = p;
      }, token);
      if (!mounted) return;
      final (message, completedOperation) = summary(result);
      if (completedOperation != null) {
        // Bulk delete removes rows off the list; drop their selection so the
        // toolbar does not keep offering to delete them.
        setState(() => _selectedSiteIds.clear());
      }
      AppDialogs.showToast(context, message);
    } finally {
      // Close only the route this batch pushed, and only while it is still
      // active: a route the user opened on top stays, and a route already
      // gone is not removed twice. Wait for the route to finish its reverse
      // transition before disposing the progress it renders — an already
      // popped route still completes this future from its own disposal.
      if (route.isActive && route.navigator?.mounted == true) {
        route.navigator!.removeRoute(route);
      }
      await route.completed;
      progress.dispose();
    }
  }
}
