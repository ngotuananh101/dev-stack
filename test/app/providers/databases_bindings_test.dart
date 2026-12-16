import 'package:dev_stack/app/providers/databases_bindings.dart';
import 'package:dev_stack/features/apps/data/apps_provider.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/databases/presentation/providers/database_runtime.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Owner extends Apps {
  _Owner(this.calls);
  int _builds = 0;
  String get _name => _builds == 1 ? 'first' : 'second';
  final List<String> calls;
  @override
  Future<List<AppModel>> build() async {
    _builds++;
    return [];
  }

  @override
  Future<void> startService(AppModel app) async => calls.add('$_name:start');
  @override
  Future<void> stopService(AppModel app) async => calls.add('$_name:stop');
}

void main() {
  test('an existing runtime handle follows Apps invalidation', () async {
    final calls = <String>[];
    final container = ProviderContainer.test(
      overrides: [
        ...databasesOverrides(),
        appsProvider.overrideWith(() => _Owner(calls)),
      ],
    );
    final runtime = container.read(databaseRuntimeProvider);
    final app = AppModel(
      appId: 'mysql',
      name: 'MySQL',
      categories: ['database'],
    );
    await runtime.startService(app);
    container.invalidate(appsProvider);
    await runtime.stopService(app);
    expect(calls, ['first:start', 'second:stop']);
  });
}
