import 'package:dev_stack/app/providers/logs_bindings.dart';
import 'package:dev_stack/features/apps/data/apps_provider.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/logs/presentation/providers/logs_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../features/logs/support/logs_fakes.dart';

class _Apps extends Apps {
  @override
  Future<List<AppModel>> build() async => [];
}

AppModel _app(String id, String line, {bool installed = true}) => AppModel(
  appId: id,
  name: id.toUpperCase(),
  categories: const ['database'],
  isInstalled: installed,
  status: 'installed',
  installedVersion: '1',
)..serviceLogs.add(line);

void main() {
  test(
    'projects immutable live sources and clears only the current Apps row',
    () async {
      final scope = ProviderContainer.test(
        overrides: [
          appsProvider.overrideWith(_Apps.new),
          ...logsOverrides(files: FakeLogFiles()),
        ],
      );
      final view = scope.listen(logsViewProvider, (_, _) {});
      await scope.read(appsProvider.future);
      final apps = scope.read(appsProvider.notifier);
      final first = _app('first', 'old')..serviceStatus = 'running';
      final neighbor = _app('neighbor', 'other');
      apps.publishApps([
        _app('missing', 'hidden', installed: false),
        first,
        neighbor,
      ]);
      await scope.pump();
      final sources = view.read().services;
      expect(sources.map((source) => source.id), ['first', 'neighbor']);
      expect(sources.first.name, 'FIRST');
      expect(sources.first.isRunning, isTrue);
      expect(sources.first.lines, ['old']);
      expect(() => sources.first.lines.clear(), throwsUnsupportedError);

      final replacement = _app('first', 'new');
      apps.publishApps([replacement, neighbor]);
      scope.read(logsControllerProvider.notifier).clearService('first');
      await scope.pump();
      expect(first.serviceLogs, ['old']);
      expect(replacement.serviceLogs, isEmpty);
      expect(neighbor.serviceLogs, ['other']);
      expect(view.read().lines, isEmpty);
      replacement.serviceLogs.add('later');
      apps.notifyUpdate(force: true);
      await scope.pump();
      expect(view.read().lines, ['later']);
      expect(sources.first.lines, ['old']);
    },
  );
}
