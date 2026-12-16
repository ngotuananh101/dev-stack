import 'package:dev_stack/app/providers/apps_bindings.dart';
import 'package:dev_stack/core/services/log_service.dart';
import 'package:dev_stack/features/apps/data/app_service_manager.dart';
import 'package:dev_stack/features/apps/data/apps_provider.dart';
import 'package:dev_stack/features/apps/data/apps_repository.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/apps/presentation/providers/apps_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Stores only the serialized extra info, so the re-read list is built from
/// what was persisted rather than from the object the caller mutated.
class _Repository implements AppsRepository {
  _Repository(this.storedExtraInfoJson);

  String? storedExtraInfoJson;
  int saveCount = 0;
  int loadCount = 0;

  @override
  Future<List<AppModel>> getAll() async {
    loadCount++;
    return [
      AppModel(
        appId: 'php82',
        name: 'PHP 8.2',
        categories: const ['runtime'],
        groupName: 'php',
        versions: const ['8.2.10'],
        extraInfoJson: storedExtraInfoJson,
      ),
    ];
  }

  @override
  Future<void> save(AppModel app) async {
    saveCount++;
    storedExtraInfoJson = app.extraInfoJson;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Services extends AppServiceManager {
  _Services() : super(LogService());

  @override
  void syncAppState(AppModel app) {}
}

void main() {
  late _Repository repository;
  late ProviderContainer container;

  setUp(() {
    repository = _Repository('{"bind_address": "127.0.0.1", "port": "9000"}');
    container = ProviderContainer.test(
      retry: (retryCount, error) => null,
      overrides: [
        ...appsOverrides(logInfo: (_) {}),
        appsRepositoryProvider.overrideWith((ref) async => repository),
        appServiceManagerProvider.overrideWithValue(_Services()),
      ],
    );
    addTearDown(container.dispose);
  });

  test(
    'a bind-address save persists the row and republishes the one owner list',
    () async {
      final app = (await container.read(appsProvider.future)).single;

      await container
          .read(appCatalogControllerProvider)
          .savePhpStartupSetting(app, 'bind_address', '0.0.0.0');

      expect(repository.saveCount, 1);
      expect(repository.storedExtraInfoJson, contains('0.0.0.0'));
      expect(repository.storedExtraInfoJson, contains('"port":"9000"'));

      // The invalidated owner re-read the repository, so every observer sees
      // the saved value from the one list.
      final republished = (await container.read(appsProvider.future)).single;
      expect(repository.loadCount, 2);
      expect(republished.extraInfo['bind_address'], '0.0.0.0');
      expect(republished.extraInfo['port'], '9000');
    },
  );

  test('a port save keeps the other setting untouched', () async {
    final app = (await container.read(appsProvider.future)).single;

    await container
        .read(appCatalogControllerProvider)
        .savePhpStartupSetting(app, 'port', '9001');

    expect(repository.saveCount, 1);
    final republished = (await container.read(appsProvider.future)).single;
    expect(republished.extraInfo['port'], '9001');
    expect(republished.extraInfo['bind_address'], '127.0.0.1');
  });
}
