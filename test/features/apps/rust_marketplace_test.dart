import 'dart:async';

import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/features/apps/application/rust_workflow.dart';
import 'package:dev_stack/app/providers/apps_bindings.dart';
import 'package:dev_stack/features/apps/data/app_service_manager.dart';
import 'package:dev_stack/features/apps/data/apps_provider.dart';
import 'package:dev_stack/features/apps/domain/app_installation.dart';
import 'package:dev_stack/features/apps/domain/rust.dart';
import 'package:dev_stack/features/apps/presentation/providers/apps_controller.dart';
import 'package:dev_stack/shared/utils/batch_models.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/apps/presentation/apps_page.dart';
import 'package:dev_stack/features/apps/presentation/app_brand_resolver.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/offline_app_ports.dart';

class _Tools extends Fake implements RustTools {
  @override
  String get location => '/fixture/sdk';
  @override
  String get hostTarget => 'x86_64-unknown-linux-gnu';
  @override
  String get compiler => '$location/bin/rustc';
  @override
  String get cargo => '$location/bin/cargo';
  bool onPath = false, removed = false, fail = false;
  String current = 'stable';
  final installed = ['stable'];
  final actions = <(RustAction, String)>[];
  @override
  Future<void> setPath(bool enabled) async => onPath = enabled;
  @override
  Future<String?> conflict() async => 'Another Rust installation was found.';
  @override
  Future<void> cleanup() async => removed = true;
  @override
  Future<void> bootstrap(CancelToken token) async {}
  @override
  Future<String> verify(String channel) async =>
      channel == 'stable' ? '1.88.0' : '1.90.0-nightly';
  @override
  Future<RustChannels> channels() async => (current: current, names: installed);
  @override
  Future<RustState> inspect(RustChannels channels) async {
    if (fail) throw StateError('rustup unavailable');
    return RustState(
      current: current,
      toolchains: installed.toList(),
      components: {'cargo': true, 'rust-src': false},
      targets: {hostTarget: true, 'wasm32-unknown-unknown': false},
      packages: {'ripgrep': '14.1.0'},
    );
  }

  @override
  Future<void> apply(
    RustAction action,
    String name,
    String channel, {
    CancelToken? token,
  }) async {
    actions.add((action, name));
    if (action == RustAction.install && !installed.contains(name)) {
      installed.add(name);
    }
    if (action == RustAction.use) current = name;
  }
}

class _Store extends Fake implements AppInstallationStore {
  @override
  Future<void> ready() async {}
  @override
  Future<void> save(AppModel app) async {}
  @override
  Future<void> delete(String id) async {}
}

void main() {
  late _Tools tools;
  late AppModel rust;
  late ProviderContainer scope;
  var builds = 0;
  setUp(() {
    tools = _Tools();
    builds = 0;
    rust = AppModel(appId: 'rust', name: 'Rust', categories: ['runtime']);
    scope = ProviderContainer(
      overrides: [
        appsRepositoryProvider.overrideWith(
          (ref) async => StaticAppsRepository([rust]),
        ),
        appServiceManagerProvider.overrideWithValue(StaticAppServiceManager()),
        ...appsOverrides(
          feed: RecordingOfflineCatalogFeed(),
          logInfo: (_) {},
          rustWorkflow: (ref) => RustWorkflow(
            runtime: tools,
            store: _Store(),
            prerequisite: () async => 'install build tools',
            installPrerequisite: () async {
              builds++;
            },
            publish: (_) =>
                ref.read(appsProvider.notifier).notifyUpdate(force: true),
          ),
        ),
      ],
    );
    addTearDown(scope.dispose);
  });

  test('Marketplace shares Rust operations, cancellation and safe uninstall with the Apps owner', () async {
    await scope.read(appsProvider.future);
    final controller = scope.read(appCatalogControllerProvider);
    final prompt = Completer<bool>();
    final asked = Completer<String>();
    final install = controller.toggleInstallation(
      rust,
      'stable',
      askPermission: (command) {
        asked.complete(command);
        return prompt.future;
      },
    );
    expect(await asked.future, 'install build tools');
    expect(controller.cancelInstall('rust'), isTrue);
    prompt.complete(true);
    await install;
    expect(controller.cancelInstall('rust'), isFalse);
    expect(builds, 0);
    expect(rust.isInstalled, isFalse);
    await controller.toggleInstallation(
      rust,
      'stable',
      askPermission: (_) async => true,
    );
    expect(builds, 1);
    expect(rust.installedVersion, '1.88.0');
    await controller.togglePath(rust);
    expect(tools.onPath, isTrue);
    await scope.read(appsProvider.notifier).uninstall(rust);
    expect(tools.onPath, isFalse);
    expect(tools.removed, isTrue);
    expect(rust.isInstalled, isFalse);
    await controller.toggleInstallation(
      rust,
      'stable',
      askPermission: (_) async => true,
    );
    await controller.toggleInstallation(rust, null);
    expect(rust.isInstalled, isFalse);
  });

  testWidgets(
    'install stable asks permission, finishes and warns before shadowing another Rust',
    (tester) async {
      rust
        ..versions = ['stable']
        ..versionLinks = {'stable': 'https://example.invalid/rustup-init'};
      await tester.binding.setSurfaceSize(const Size(1400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: scope,
          child: const MaterialApp(home: Scaffold(body: AppsPage())),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('Manage Rust Toolchains'), findsNothing);
      await tester.tap(find.byTooltip('Install'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('stable'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Install stable'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(builds, 0);
      await tester.tap(find.text('ALLOW'));
      await tester.pumpAndSettle();
      expect(builds, 1);
      expect(find.text('Installation Completed'), findsOneWidget);
      await tester.tap(find.text('Finish'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(find.textContaining('Another Rust installation'), findsOneWidget);
      await tester.tap(find.text('CLOSE'));
      await tester.pumpAndSettle();
      expect(tools.onPath, isFalse);
    },
  );

  testWidgets('retry inspection and manage all four tabs through Marketplace', (
    tester,
  ) async {
    rust
      ..isInstalled = true
      ..status = 'installed'
      ..location = tools.location
      ..cliFilePath = tools.cargo;
    tools.fail = true;
    await tester.binding.setSurfaceSize(const Size(1400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: const MaterialApp(home: Scaffold(body: AppsPage())),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> tap(Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tap(find.byTooltip('Manage Rust Toolchains'));
    expect(find.textContaining('rustup unavailable'), findsOneWidget);
    tools.fail = false;
    await tap(find.text('Retry'));
    expect(find.byTooltip('Remove stable'), findsNothing);
    await tap(find.byTooltip('Install nightly'));
    await tap(find.byTooltip('Make nightly default'));
    expect(rust.installedVersion, '1.90.0-nightly');
    await tester.binding.setSurfaceSize(const Size(650, 600));
    await tester.pumpAndSettle();
    await tap(find.text('Components'));
    expect(find.byTooltip('Remove cargo'), findsNothing);
    await tap(find.byTooltip('Install rust-src'));
    await tap(find.text('Targets'));
    expect(find.byTooltip('Remove ${tools.hostTarget}'), findsNothing);
    await tap(find.byTooltip('Install wasm32-unknown-unknown'));
    await tap(find.text('Cargo'));
    await tap(find.byTooltip('Remove ripgrep'));
    await tap(find.text('REMOVE'));
    expect(
      tools.actions,
      containsAllInOrder([
        (RustAction.install, 'nightly'),
        (RustAction.use, 'nightly'),
        (RustAction.addComponent, 'rust-src'),
        (RustAction.addTarget, 'wasm32-unknown-unknown'),
        (RustAction.removePackage, 'ripgrep'),
      ]),
    );
  });
  test('Rust SDK has its own fallback, distinct from RustFS', () {
    expect(AppBrandResolver.fallbackIcon('rust'), Icons.code);
    expect(AppBrandResolver.iconFileName('rustfs'), 'rustfs');
    expect(
      AppBrandResolver.iconColor('rust'),
      isNot(AppBrandResolver.iconColor('rustfs')),
    );
  });

  testWidgets(
    'only installed Rust offers toolchain management and explains what uninstall preserves',
    (tester) async {
      final db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
      addTearDown(db.close);
      await tester.binding.setSurfaceSize(const Size(1400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final app = AppModel(
        appId: 'rust',
        name: 'Rust',
        categories: ['runtime'],
        isInstalled: true,
        status: 'installed',
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: offlineAppsOverrides(db: db, apps: [app]),
          child: const MaterialApp(home: Scaffold(body: AppsPage())),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('Manage Rust Toolchains'), findsOneWidget);
      await tester.tap(find.byTooltip('Uninstall'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Cargo packages'), findsOneWidget);
    },
  );
}
