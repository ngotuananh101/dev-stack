import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../domain/app_model.dart';
import '../../../shared/providers/error_provider.dart';
import 'providers/apps_controller.dart';
import 'widgets/marketplace_header.dart';
import 'widgets/category_bar.dart';
import 'widgets/compact_apps_table.dart';
import '../../../shared/utils/app_dialogs.dart';

class AppsPage extends ConsumerStatefulWidget {
  const AppsPage({super.key});

  @override
  ConsumerState<AppsPage> createState() => _AppsPageState();
}

class _AppsPageState extends ConsumerState<AppsPage> {
  String? _selectedCategory;
  bool _didAutoRefreshCatalog = false;

  @override
  void initState() {
    super.initState();
    // Try refreshing the app catalog once per launch when online; failures
    // are silent (offline keeps the cached/bundled list).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_didAutoRefreshCatalog) return;
      _didAutoRefreshCatalog = true;
      ref.read(appCatalogControllerProvider).autoUpdateCatalog();
    });
  }

  List<AppModel> _filterApps(List<AppModel> apps) {
    var filtered = apps;

    // Filter by category
    if (_selectedCategory != null) {
      filtered = filtered.where((app) {
        return app.categories.any(
          (cat) => cat.toLowerCase() == _selectedCategory!.toLowerCase(),
        );
      }).toList();
    }

    return filtered;
  }

  Map<String, int> _getCategoryCounts(List<AppModel> apps) {
    final counts = <String, int>{'all': apps.length};

    for (final app in apps) {
      for (final cat in app.categories) {
        final normalizedCat = cat.toLowerCase();
        counts[normalizedCat] = (counts[normalizedCat] ?? 0) + 1;
      }
    }

    return counts;
  }

  @override
  Widget build(BuildContext context) {
    final appsAsync = ref.watch(appsListProvider);

    // Listen for global errors
    ref.listen(appErrorProvider, (previous, next) {
      if (next != null) {
        AppDialogs.showError(context, title: 'Error', message: next);
        ref.read(appErrorProvider.notifier).clearError();
      }
    });

    return Container(
      color: AppColors.background,
      padding: const EdgeInsets.all(32),
      child: appsAsync.when(
        data: (apps) {
          final filteredApps = _filterApps(apps);
          final categoryCounts = _getCategoryCounts(apps);

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header
              MarketplaceHeader(
                onUpdate: _handleUpdateList,
                actions: CategoryBar(
                  selectedCategory: _selectedCategory,
                  onCategoryChanged: (value) {
                    setState(() {
                      _selectedCategory = value;
                    });
                  },
                  categoryCounts: categoryCounts,
                ),
              ),
              const SizedBox(height: 24),
              Expanded(
                child: CompactAppsTable(
                  key: ValueKey(_selectedCategory),
                  apps: filteredApps,
                  onToggleInstall: (app, version) async {
                    try {
                      await ref
                          .read(appCatalogControllerProvider)
                          .toggleInstallation(
                            app,
                            version,
                            askPermission: (command) async {
                              if (!context.mounted) return false;
                              return AppDialogs.showPermissionRequest(
                                context,
                                title: 'Install Rust build tools?',
                                message: 'Rust needs native build tools to compile and link programs. This command may request administrator access.',
                                command: command,
                              );
                            },
                          );
                    } catch (e) {
                      if (!context.mounted) return;
                      AppDialogs.showError(
                        context,
                        title: 'Action Failed',
                        message: e.toString().replaceFirst('Exception: ', ''),
                      );
                    }
                  },
                  onTogglePath: (app) async {
                    try {
                      if (app.appId == 'rust' && !app.isAddedToPath) {
                        final warning = await ref
                            .read(appRustControllerProvider)
                            .conflict();
                        if (!context.mounted) return;
                        if (warning != null) {
                          var confirmed = false;
                          await AppDialogs.showConfirm(
                            context: context,
                            title: 'Rust PATH conflict',
                            text: warning,
                            confirmBtnText: 'CONTINUE',
                            onConfirm: () => confirmed = true,
                          );
                          if (!confirmed ||
                              !context.mounted ||
                              app.isAddedToPath) {
                            return;
                          }
                        }
                      }
                      await ref
                          .read(appCatalogControllerProvider)
                          .togglePath(app);
                    } catch (error) {
                      if (context.mounted) {
                        await AppDialogs.showError(
                          context,
                          title: 'PATH update failed',
                          message: error.toString(),
                        );
                      }
                      return;
                    }
                    if (!context.mounted) return;
                    final status = app.isAddedToPath
                        ? 'Added to'
                        : 'Removed from';
                    AppDialogs.showToast(
                      context,
                      app.appId == 'rust'
                          ? 'Rust $status PATH. Open a new terminal to apply the change.'
                          : '${app.name} $status system PATH',
                    );
                  },
                  onStartService: (app) async {
                    await ref
                        .read(appCatalogControllerProvider)
                        .startService(app);
                  },
                  onStopService: (app) async {
                    await ref
                        .read(appCatalogControllerProvider)
                        .stopService(app);
                  },
                  onRestartService: (app) async {
                    await ref
                        .read(appCatalogControllerProvider)
                        .restartService(app);
                  },
                  onChangeDefault: (appId) async {
                    await ref
                        .read(appCatalogControllerProvider)
                        .changeDefaultPhp(appId);

                    if (!context.mounted) return;
                    AppDialogs.showToast(
                      context,
                      'Set as Default PHP successful',
                    );
                  },
                  onOpen: (app) async {
                    await ref.read(appCatalogControllerProvider).openApp(app);
                  },
                  onCancelInstall: (app) {
                    ref
                        .read(appCatalogControllerProvider)
                        .cancelInstall(app.appId);
                  },
                ),
              ),
            ],
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, stack) => Center(child: Text('Error: $err')),
      ),
    );
  }

  Future<void> _handleUpdateList() async {
    try {
      await ref.read(appCatalogControllerProvider).updateCatalog();

      if (!mounted) return;

      AppDialogs.showToast(context, 'App list updated successfully');
    } catch (e) {
      if (!mounted) return;

      AppDialogs.showError(
        context,
        title: 'Update Failed',
        message: 'Could not update app list: $e',
      );
    }
  }
}
