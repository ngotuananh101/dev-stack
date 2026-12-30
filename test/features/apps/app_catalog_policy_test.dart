import 'package:dev_stack/app/providers/apps_bindings.dart';
import 'package:dev_stack/features/apps/application/app_catalog_policy.dart';
import 'package:dev_stack/features/apps/domain/app_effects.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/apps/presentation/providers/apps_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// A feed that records every requested URL and can fail on demand.
class _FakeFeed implements AppCatalogFeed {
  _FakeFeed({this.error});

  Object? error;
  final List<String> requestedUrls = [];

  int get updateCount => requestedUrls.length;

  @override
  Future<void> update(String url) async {
    requestedUrls.add(url);
    final failure = error;
    if (failure != null) throw failure;
  }
}

/// The keep-alive owner stand-in: only its object identity matters.
class _FakeOwner {}

class _FakePublication implements AppCatalogPublication {
  _FakePublication({List<AppModel>? apps, this.ownerKey = const _NeverOwner()})
    : _current = apps;

  List<AppModel>? _current;
  final Object ownerKey;
  int awaitInitialCalls = 0;
  int reloadCount = 0;
  Object? reloadError;
  bool reloadCalled = false;

  final List<List<AppModel>> publishedApps = [];
  final List<Object> publishedErrors = [];
  int loadingCount = 0;

  @override
  List<AppModel>? get currentApps => _current;

  @override
  Object get ownerIdentity => ownerKey;

  @override
  AppCatalogOwner get owner => const _NeverOwner();

  @override
  Future<void> awaitInitial() async {
    awaitInitialCalls++;
  }

  @override
  void publishLoading() {
    loadingCount++;
    _current = null;
  }

  @override
  void publishApps(List<AppModel> apps) {
    publishedApps.add(apps);
    _current = apps;
  }

  @override
  void publishError(Object error, StackTrace stackTrace) {
    publishedErrors.add(error);
    _current = null;
  }

  @override
  Future<void> reload() async {
    reloadCalled = true;
    reloadCount++;
    final failure = reloadError;
    if (failure != null) throw failure;
  }
}

class _NeverOwner implements AppCatalogOwner {
  const _NeverOwner();

  @override
  Future<void> toggleInstallation(
    AppModel app,
    String? version, {
    Future<bool> Function(String command)? askPermission,
  }) async {}

  @override
  Future<void> togglePath(AppModel app) async {}

  @override
  bool cancelInstall(String appId) => false;

  @override
  Future<void> startService(AppModel app) async {}

  @override
  Future<void> stopService(AppModel app) async {}

  @override
  Future<void> restartService(AppModel app) async {}

  @override
  Future<void> changeDefaultPhp(String appId) async {}

  @override
  Future<void> openApp(AppModel app) async {}

  @override
  Future<void> savePhpStartupSetting(
    AppModel app,
    String key,
    String value,
  ) async {}
}

const _catalogUrl = 'https://example.test/apps-linux-v2.json';

AppCatalogPolicy _policy(
  _FakeFeed feed,
  _FakePublication publication, {
  void Function(String message)? logInfo,
}) => AppCatalogPolicy(
  feed: feed,
  publication: publication,
  catalogUrl: _catalogUrl,
  logInfo: logInfo,
);

AppModel _nginx() =>
    AppModel(appId: 'nginx', name: 'Nginx', categories: const ['webserver']);

void main() {
  group('AppCatalogPolicy.updateCatalog', () {
    test('publishes loading, then reloads the one owner list', () async {
      final feed = _FakeFeed();
      final publication = _FakePublication(apps: [_nginx()]);
      final policy = _policy(feed, publication);

      await policy.updateCatalog();

      expect(feed.requestedUrls, [_catalogUrl]);
      expect(publication.loadingCount, 1);
      expect(publication.reloadCalled, isTrue);
      // A successful manual update does not publish a list itself: the owner's
      // reload publishes the fresh one, so there is exactly one source.
      expect(publication.publishedApps, isEmpty);
      expect(publication.publishedErrors, isEmpty);
    });

    test(
      'restores the last good list and rethrows when the download fails',
      () async {
        final previous = [_nginx()];
        final failure = FormatException('Missing catalog name');
        final feed = _FakeFeed(error: failure);
        final publication = _FakePublication(apps: previous);
        final policy = _policy(feed, publication);

        await expectLater(policy.updateCatalog(), throwsA(same(failure)));

        expect(publication.loadingCount, 1);
        expect(publication.publishedApps, [previous]);
        expect(publication.publishedErrors, isEmpty);
        expect(publication.reloadCalled, isFalse);
      },
    );

    test('publishes the error only when there was no previous list', () async {
      final failure = FormatException('Missing catalog name');
      final feed = _FakeFeed(error: failure);
      final publication = _FakePublication(apps: null);
      final policy = _policy(feed, publication);

      await expectLater(policy.updateCatalog(), throwsA(same(failure)));

      expect(publication.publishedApps, isEmpty);
      expect(publication.publishedErrors, [failure]);
    });
  });

  group('production composition logging', () {
    test('the silent refresh logs through the injected callback', () async {
      final messages = <String>[];
      final feed = _FakeFeed();
      final container = ProviderContainer.test(
        overrides: [
          ...appsOverrides(
            feed: feed,
            publication: _FakePublication(apps: [_nginx()]),
            logInfo: messages.add,
          ),
        ],
      );
      addTearDown(container.dispose);

      await container.read(appCatalogControllerProvider).autoUpdateCatalog();

      expect(feed.updateCount, 1);
      expect(messages.single, 'App catalog auto-updated on startup');
    });

    test('an offline silent refresh logs the skip, never an error', () async {
      final messages = <String>[];
      final feed = _FakeFeed(error: const SocketExceptionStub());
      final container = ProviderContainer.test(
        overrides: [
          ...appsOverrides(
            feed: feed,
            publication: _FakePublication(apps: [_nginx()]),
            logInfo: messages.add,
          ),
        ],
      );
      addTearDown(container.dispose);

      await container.read(appCatalogControllerProvider).autoUpdateCatalog();

      expect(messages.single, startsWith('App catalog auto-update skipped:'));
      expect(messages.single, contains('SocketExceptionStub'));
    });
  });

  group('AppCatalogPolicy.autoUpdateCatalog', () {
    test('waits for the initial list before touching the feed', () async {
      final events = <String>[];
      final feed = _FakeFeed();
      final publication = _FakePublication(apps: [_nginx()]);
      final policy = AppCatalogPolicy(
        feed: _OrderedFeed(feed, () => events.add('update')),
        publication: _OrderedPublication(
          publication,
          () => events.add('awaitInitial'),
          () => events.add('reload'),
        ),
        catalogUrl: _catalogUrl,
      );

      await policy.autoUpdateCatalog();

      expect(events, ['awaitInitial', 'update', 'reload']);
    });

    test('swallows an offline failure and keeps the list', () async {
      final messages = <String>[];
      final feed = _FakeFeed(error: const SocketExceptionStub());
      final publication = _FakePublication(apps: [_nginx()]);
      final policy = _policy(feed, publication, logInfo: messages.add);

      await policy.autoUpdateCatalog();

      expect(publication.loadingCount, 0);
      expect(publication.publishedApps, isEmpty);
      expect(publication.publishedErrors, isEmpty);
      expect(publication.reloadCalled, isFalse);
      expect(messages.single, contains('skipped'));
    });

    test('runs once per root owner, even across a remount', () async {
      final feed = _FakeFeed();
      final owner = _FakeOwner();
      final publication = _FakePublication(apps: [_nginx()], ownerKey: owner);
      final policy = _policy(feed, publication);

      await policy.autoUpdateCatalog();
      await policy.autoUpdateCatalog();
      // A second Marketplace mount requests the silent refresh again.
      await policy.autoUpdateCatalog();

      expect(feed.updateCount, 1);
      expect(publication.awaitInitialCalls, 1);
      expect(publication.reloadCount, 1);
    });

    test('a new owner after invalidation may refresh again', () async {
      final feed = _FakeFeed();
      final first = _FakePublication(apps: [_nginx()], ownerKey: _FakeOwner());
      final second = _FakePublication(apps: [_nginx()], ownerKey: _FakeOwner());

      await _policy(feed, first).autoUpdateCatalog();
      await _policy(feed, second).autoUpdateCatalog();

      expect(feed.updateCount, 2);
      expect(first.reloadCount, 1);
      expect(second.reloadCount, 1);
    });

    test(
      'a failed automatic download leaves retry to the next owner',
      () async {
        final feed = _FakeFeed(error: const SocketExceptionStub());
        final owner = _FakeOwner();
        final publication = _FakePublication(apps: [_nginx()], ownerKey: owner);
        final policy = _policy(feed, publication);

        await policy.autoUpdateCatalog();
        await policy.autoUpdateCatalog();

        expect(feed.updateCount, 1);
      },
    );
  });
}

/// Feed wrapper that records when policy calls it.
class _OrderedFeed implements AppCatalogFeed {
  _OrderedFeed(this._inner, this._onUpdate);

  final _FakeFeed _inner;
  final void Function() _onUpdate;

  @override
  Future<void> update(String url) {
    _onUpdate();
    return _inner.update(url);
  }
}

/// Publication wrapper that records the ordering of awaitInitial and reload.
class _OrderedPublication implements AppCatalogPublication {
  _OrderedPublication(this._inner, this._onAwaitInitial, this._onReload);

  final _FakePublication _inner;
  final void Function() _onAwaitInitial;
  final void Function() _onReload;

  @override
  List<AppModel>? get currentApps => _inner.currentApps;

  @override
  Object get ownerIdentity => _inner.ownerIdentity;

  @override
  AppCatalogOwner get owner => _inner.owner;

  @override
  Future<void> awaitInitial() {
    _onAwaitInitial();
    return _inner.awaitInitial();
  }

  @override
  void publishLoading() => _inner.publishLoading();

  @override
  void publishApps(List<AppModel> apps) => _inner.publishApps(apps);

  @override
  void publishError(Object error, StackTrace stackTrace) =>
      _inner.publishError(error, stackTrace);

  @override
  Future<void> reload() {
    _onReload();
    return _inner.reload();
  }
}

/// A transport failure type without importing dart:io into the policy test.
class SocketExceptionStub implements Exception {
  const SocketExceptionStub();
}
