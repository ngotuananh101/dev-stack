import 'dart:async';

import 'package:dev_stack/features/sites/application/site_mutation_workflow.dart';
import 'package:dev_stack/features/sites/domain/batch_models.dart';
import 'package:dev_stack/features/sites/domain/site_effects.dart';
import 'package:dev_stack/features/sites/domain/site_model.dart';
import 'package:dev_stack/features/sites/domain/site_store.dart';
import 'package:dev_stack/shared/utils/batch_models.dart';
import 'package:flutter_test/flutter_test.dart';

/// In-memory [SiteStore] that records every operation in [calls].
final class _FakeStore implements SiteStore {
  final List<String> calls = [];
  final Map<int, SiteModel> rows = {};
  int _nextId = 1;

  @override
  List<SiteModel> list() => rows.values.toList();

  @override
  SiteModel? get(int id) => rows[id];

  @override
  List<SiteModel> listAutoStartCli() => rows.values
      .where((site) => site.autoStart && site.siteType == 'cli')
      .toList();

  @override
  SiteModel insert(SiteModel site) {
    calls.add('insert:${site.domain}');
    site.id = _nextId++;
    rows[site.id] = site;
    return site;
  }

  @override
  List<SiteModel> insertAll(List<SiteModel> sites) {
    calls.add('insertAll:${sites.map((s) => s.domain).join(',')}');
    return sites.map(insert).toList();
  }

  @override
  void update(SiteModel site) {
    calls.add('update:${site.domain}:${site.useSsl}');
    rows[site.id] = site;
  }

  @override
  void deleteAll(Iterable<int> ids) {
    final list = ids.toList();
    calls.add('deleteAll:${list.join(',')}');
    for (final id in list) {
      rows.remove(id);
    }
  }
}

final class _FakeFiles implements SiteFileEffects {
  final List<String> calls = [];

  /// A shared cross-fake log a test can use to assert ordering (e.g. the CLI
  /// stop is invoked before the vhost removal).
  List<String>? order;
  final Set<String> certificates = {};
  final Set<String> vhostFailures = {};
  final Set<String> certificateFailures = {};
  final Set<String> removalFailures = {};
  final List<bool> generatedForces = [];

  @override
  Future<bool> hasCertificate(String domain) async =>
      certificates.contains(domain);

  @override
  Future<void> generateCertificate(String domain, {required bool force}) async {
    calls.add('cert:$domain:$force');
    generatedForces.add(force);
    if (certificateFailures.contains(domain)) return;
    certificates.add(domain);
  }

  @override
  Future<void> removeCertificate(String domain) async {
    calls.add('removeCert:$domain');
    certificates.remove(domain);
  }

  @override
  Future<void> removeVhosts(SiteModel site) async {
    calls.add('removeVhosts:${site.domain}');
    order?.add('removeVhosts:${site.domain}');
    if (removalFailures.contains(site.domain)) {
      throw StateError('locked ${site.domain}');
    }
  }

  @override
  Future<void> writeVhosts(SiteModel site) async {
    calls.add('vhosts:${site.domain}:${site.useSsl}');
    if (vhostFailures.contains(site.domain)) {
      throw StateError('bad config ${site.domain}');
    }
  }
}

final class _FakeCli implements SiteCliLifecycle {
  final List<String> calls = [];

  /// Stops that never complete on their own: the test controls them, so it can
  /// prove the workflow does not await the stop.
  final Map<int, Completer<bool>> pendingStops = {};

  /// Shared cross-fake order log, see [_FakeFiles.order].
  List<String>? order;

  @override
  Future<bool> startSite(SiteModel site) async {
    calls.add('start:${site.domain}');
    return true;
  }

  @override
  Future<bool> restartSite(SiteModel site) async {
    calls.add('restart:${site.domain}');
    return true;
  }

  @override
  Future<bool> stopSite(int siteId) {
    calls.add('stop:$siteId');
    order?.add('stop:$siteId');
    final pending = pendingStops[siteId];
    if (pending != null) return pending.future;
    return Future<bool>.value(true);
  }
}

void main() {
  late _FakeStore store;
  late _FakeFiles files;
  late _FakeCli cli;
  late List<String> warnings;
  late List<String> errors;
  late List<List<String>> hostsWrites;
  late List<List<String>> published;
  late int reloads;
  late bool hostsOk;

  /// Builds a workflow whose effects are the scripted fakes above.
  ///
  /// [gate] lets a test block the reload until it wants the restart to finish.
  SiteMutationWorkflow build({Future<void>? Function()? reload}) {
    final log = SiteLogSink(warning: warnings.add, error: errors.add);
    return SiteMutationWorkflow(
      store: store,
      files: files,
      cli: cli,
      log: log,
      updateManagedHosts: (lines) async {
        hostsWrites.add(lines);
        return hostsOk;
      },
      publishSites: (sites) =>
          published.add(sites.map((s) => s.domain).toList()),
      reloadWebservers: () {
        reloads++;
        return reload?.call() ?? Future<void>.value();
      },
      phpPortFor: (appId) => appId == 'php82' ? 9082 : 9000,
    );
  }

  setUp(() {
    store = _FakeStore();
    files = _FakeFiles();
    cli = _FakeCli();
    warnings = [];
    errors = [];
    hostsWrites = [];
    published = [];
    reloads = 0;
    hostsOk = true;
  });

  group('single add', () {
    test(
      'generates the cert, vhosts, hosts and restart once in order',
      () async {
        final workflow = build();

        await workflow.addSite(
          domain: 'app.test',
          rootDir: '/srv/app',
          siteType: 'static',
          useSsl: true,
        );

        expect(files.calls, ['cert:app.test:false', 'vhosts:app.test:true']);
        expect(files.generatedForces, [false]);
        expect(store.calls, ['insert:app.test']);
        expect(hostsWrites, [
          ['127.0.0.1 app.test'],
        ]);
        expect(published, [
          ['app.test'],
        ]);
        expect(reloads, 1);
        expect(errors, isEmpty);
      },
    );

    test(
      'rolls the row back when config generation fails and rethrows',
      () async {
        files.vhostFailures.add('app.test');
        final workflow = build();

        await expectLater(
          workflow.addSite(
            domain: 'app.test',
            rootDir: '/srv/app',
            siteType: 'static',
            useSsl: false,
          ),
          throwsA(isA<StateError>()),
        );

        // The row never survives without a vhost, and no finalize ran.
        expect(store.rows, isEmpty);
        expect(store.calls, ['insert:app.test', 'deleteAll:1']);
        expect(hostsWrites, isEmpty);
        expect(reloads, 0);
      },
    );

    test('retries a missing certificate once then disables SSL', () async {
      files.certificateFailures.add('app.test');
      final workflow = build();

      await workflow.addSite(
        domain: 'app.test',
        rootDir: '/srv/app',
        siteType: 'static',
        useSsl: true,
      );

      expect(files.calls, [
        'cert:app.test:false',
        'cert:app.test:true',
        'vhosts:app.test:false',
      ]);
      expect(warnings, ['Certificate missing for app.test, retrying once...']);
      expect(errors, ['Failed to generate SSL for app.test, disabling SSL']);
      expect(store.rows.values.single.useSsl, isFalse);
      expect(reloads, 1);
    });

    test('validates before touching the store', () async {
      final workflow = build();

      await expectLater(
        workflow.addSite(
          domain: '../escape',
          rootDir: '/srv/app',
          siteType: 'static',
          useSsl: false,
        ),
        throwsArgumentError,
      );
      expect(store.calls, isEmpty);
      expect(files.calls, isEmpty);
      expect(reloads, 0);
    });

    test(
      'a failed hosts write logs but still refreshes and restarts',
      () async {
        hostsOk = false;
        final workflow = build();

        await workflow.addSite(
          domain: 'app.test',
          rootDir: '/srv/app',
          siteType: 'static',
          useSsl: false,
        );

        expect(
          errors.single,
          contains('Failed to update the Windows hosts file'),
        );
        expect(published, [
          ['app.test'],
        ]);
        expect(reloads, 1);
      },
    );

    test('auto-start CLI starts after finalize', () async {
      final workflow = build();

      await workflow.addSite(
        domain: 'cli.test',
        rootDir: '/srv/cli',
        siteType: 'cli',
        command: 'npm run dev',
        port: 3100,
        autoStart: true,
        useSsl: false,
      );
      // The start is fire-and-forget; let its microtask land.
      await Future<void>.delayed(Duration.zero);

      expect(cli.calls, ['start:cli.test']);
    });
  });

  group('update', () {
    test(
      'removes old vhosts on rename and keeps certs when SSL stays on',
      () async {
        final seeded = store.insert(
          SiteModel(
            domain: 'old.test',
            rootDir: '/srv/old',
            siteType: 'static',
            useSsl: true,
          ),
        );
        files.certificates.add('new.test');
        final workflow = build();

        await workflow.updateSite(
          id: seeded.id,
          domain: 'new.test',
          rootDir: '/srv/new',
          siteType: 'static',
          useSsl: true,
        );

        // The cert is (re)generated before the vhost even though it exists: the
        // single update path always asks mkcert, then checks the files.
        expect(files.calls, [
          'removeVhosts:old.test',
          'cert:new.test:false',
          'vhosts:new.test:true',
        ]);
        expect(store.calls, ['insert:old.test', 'update:new.test:true']);
        expect(hostsWrites, [
          ['127.0.0.1 new.test'],
        ]);
        expect(reloads, 1);
      },
    );

    test('toggle SSL off removes the certificate, not the vhosts', () async {
      final seeded = store.insert(
        SiteModel(
          domain: 'app.test',
          rootDir: '/srv/app',
          siteType: 'static',
          useSsl: true,
        ),
      );
      final workflow = build();

      await workflow.updateSite(
        id: seeded.id,
        domain: 'app.test',
        rootDir: '/srv/app',
        siteType: 'static',
        useSsl: false,
      );

      expect(files.calls, ['removeCert:app.test', 'vhosts:app.test:false']);
    });

    test('falls back to HTTP when the cert cannot be generated', () async {
      final seeded = store.insert(
        SiteModel(domain: 'app.test', rootDir: '/srv/app', siteType: 'static'),
      );
      files.certificateFailures.add('app.test');
      final workflow = build();

      await workflow.updateSite(
        id: seeded.id,
        domain: 'app.test',
        rootDir: '/srv/app',
        siteType: 'static',
        useSsl: true,
      );

      expect(files.generatedForces, [false, true]);
      expect(
        errors,
        contains(
          'Failed to generate SSL for app.test, keeping the site on HTTP',
        ),
      );
      expect(store.rows.values.single.useSsl, isFalse);
    });

    test('restarts an auto-start CLI site after finalize', () async {
      final seeded = store.insert(
        SiteModel(
          domain: 'cli.test',
          rootDir: '/srv/cli',
          siteType: 'cli',
          command: 'npm run dev',
          port: 3100,
          autoStart: true,
        ),
      );
      final workflow = build();

      await workflow.updateSite(
        id: seeded.id,
        domain: 'cli.test',
        rootDir: '/srv/cli',
        siteType: 'cli',
        command: 'npm run dev',
        port: 3100,
        autoStart: true,
        useSsl: false,
      );
      await Future<void>.delayed(Duration.zero);

      expect(cli.calls, ['restart:cli.test']);
    });

    test('a missing row is a no-op', () async {
      final workflow = build();

      await workflow.updateSite(
        id: 404,
        domain: 'missing.test',
        rootDir: '/srv/missing',
        siteType: 'static',
        useSsl: false,
      );

      expect(files.calls, isEmpty);
      expect(reloads, 0);
    });
  });

  group('single delete', () {
    test('removes the row first, then best-effort files and restart', () async {
      final seeded = store.insert(
        SiteModel(domain: 'app.test', rootDir: '/srv/app', siteType: 'static'),
      );
      final workflow = build();

      await workflow.deleteSite(seeded.id);

      expect(store.calls, ['insert:app.test', 'deleteAll:1']);
      expect(files.calls, ['removeVhosts:app.test']);
      expect(hostsWrites, [<String>[]]);
      expect(reloads, 1);
    });

    test('keeps the row deleted when file cleanup fails', () async {
      final seeded = store.insert(
        SiteModel(domain: 'app.test', rootDir: '/srv/app', siteType: 'static'),
      );
      files.removalFailures.add('app.test');
      final workflow = build();

      await workflow.deleteSite(seeded.id);

      expect(store.rows, isEmpty);
      expect(warnings.single, contains('Site 1 deleted'));
      expect(reloads, 1);
    });

    test('stops the CLI process before removing the row', () async {
      final seeded = store.insert(
        SiteModel(
          domain: 'cli.test',
          rootDir: '/srv/cli',
          siteType: 'cli',
          command: 'npm run dev',
          port: 3100,
        ),
      );
      final workflow = build();

      await workflow.deleteSite(seeded.id);
      await Future<void>.delayed(Duration.zero);

      expect(cli.calls, ['stop:1']);
      expect(store.rows, isEmpty);
    });

    test(
      'restart can be suppressed without skipping hosts and refresh',
      () async {
        final seeded = store.insert(
          SiteModel(
            domain: 'app.test',
            rootDir: '/srv/app',
            siteType: 'static',
          ),
        );
        final workflow = build();

        await workflow.deleteSite(seeded.id, restartWebserver: false);

        expect(hostsWrites, hasLength(1));
        expect(published, hasLength(1));
        expect(reloads, 0);
      },
    );
  });

  group('batch create', () {
    test('cancellation removes exactly the never-started rows', () async {
      final token = CancelToken();
      late SiteMutationWorkflow workflow;
      var started = 0;
      workflow = SiteMutationWorkflow(
        store: store,
        files: _CancellingFiles(token, onStarted: () => started++),
        cli: cli,
        log: SiteLogSink(warning: warnings.add, error: errors.add),
        updateManagedHosts: (lines) async {
          hostsWrites.add(lines);
          return true;
        },
        publishSites: (sites) =>
            published.add(sites.map((s) => s.domain).toList()),
        reloadWebservers: () async => reloads++,
        phpPortFor: (_) => 9000,
      );

      final specs = [
        for (var i = 0; i < 10; i++)
          BatchSiteSpec(
            domain: 's$i.test',
            rootDir: '/srv/s$i',
            siteType: 'static',
          ),
      ];
      final progress = <BatchProgress>[];
      final result = await workflow.addSitesBatch(
        specs,
        onProgress: progress.add,
        cancel: token,
      );

      // Eight workers are admitted synchronously; the first completion
      // cancels and the remaining two never start.
      expect(started, 8);
      expect(result.cancelled, isTrue);
      expect(result.succeeded, 8);
      expect(result.skipped, 2);
      expect(result.failed, isEmpty);
      expect(store.rows.keys, [1, 2, 3, 4, 5, 6, 7, 8]);
      expect(store.calls.last, 'deleteAll:9,10');
      expect(
        warnings.single,
        contains(
          'rolled back 2 site(s) whose configuration was never generated',
        ),
      );
      // Finalization runs once even on cancel.
      expect(progress.last.phase, BatchPhase.finalizing);
      expect(published, hasLength(1));
      expect(reloads, 1);
    });

    test('keeps attempted failures and skips duplicates/proxy/root', () async {
      store.insert(
        SiteModel(domain: 'existing.test', rootDir: '/srv/e', siteType: 'php'),
      );
      files.vhostFailures.add('bad.test');
      final workflow = build();
      final progress = <BatchProgress>[];

      final result = await workflow.addSitesBatch([
        const BatchSiteSpec(
          domain: 'existing.test',
          rootDir: '/srv/e',
          siteType: 'php',
        ),
        const BatchSiteSpec(
          domain: 'bad.test',
          rootDir: '/srv/bad',
          siteType: 'php',
        ),
        const BatchSiteSpec(
          domain: 'dup.test',
          rootDir: '/srv/dup',
          siteType: 'php',
        ),
        const BatchSiteSpec(
          domain: 'dup.test',
          rootDir: '/srv/dup2',
          siteType: 'php',
        ),
        const BatchSiteSpec(
          domain: 'proxy.test',
          rootDir: '',
          siteType: 'proxy',
        ),
        const BatchSiteSpec(
          domain: 'quote.test',
          rootDir: '/srv/"quote',
          siteType: 'static',
        ),
      ], onProgress: progress.add);

      // existing + second dup + proxy + invalid root are skipped.
      expect(result.skipped, 4);
      expect(result.succeeded, 1);
      expect(result.failed, ['bad.test']);
      expect(
        store.rows.values.map((s) => s.domain),
        containsAll(['existing.test', 'bad.test', 'dup.test']),
      );
      expect(
        errors.single,
        'Batch create failed for bad.test: Bad state: bad config bad.test',
      );
      expect(progress.first.phase, BatchPhase.processing);
      expect(progress.last.phase, BatchPhase.finalizing);
      expect(reloads, 1);
    });
  });

  group('batch delete', () {
    test('commits only successful removals and finalizes once', () async {
      final keep = store.insert(
        SiteModel(domain: 'bad.test', rootDir: '/srv/bad', siteType: 'static'),
      );
      final gone = store.insert(
        SiteModel(domain: 'ok.test', rootDir: '/srv/ok', siteType: 'static'),
      );
      files.removalFailures.add('bad.test');
      final workflow = build();
      final progress = <BatchProgress>[];

      final result = await workflow.deleteSitesBatch([
        keep.id,
        gone.id,
      ], onProgress: progress.add);

      expect(result.succeeded, 1);
      expect(result.failed, ['bad.test']);
      expect(store.rows.keys, [keep.id]);
      expect(files.calls, ['removeVhosts:bad.test', 'removeVhosts:ok.test']);
      expect(progress.last.phase, BatchPhase.finalizing);
      expect(reloads, 1);
    });

    test(
      'does not await a pending CLI stop before removing files and rows',
      () async {
        final first = store.insert(
          SiteModel(
            domain: 'a.test',
            rootDir: '/srv/a',
            siteType: 'cli',
            command: 'npm run a',
            port: 3101,
          ),
        );
        store.insert(
          SiteModel(
            domain: 'b.test',
            rootDir: '/srv/b',
            siteType: 'cli',
            command: 'npm run b',
            port: 3102,
          ),
        );
        // A stop that never completes: if the workflow awaited it, the whole
        // batch would hang and the test would time out. Base invoked stop
        // without awaiting, so the batch must finish regardless.
        cli.pendingStops[1] = Completer<bool>();
        final order = <String>[];
        cli.order = order;
        files.order = order;
        final workflow = build();

        final result = await workflow.deleteSitesBatch([first.id, 2]);

        expect(result.succeeded, 2);
        expect(result.failed, isEmpty);
        // Both rows committed even though neither stop ever resolved.
        expect(store.rows, isEmpty);
        expect(cli.calls, ['stop:1', 'stop:2']);
        // Fire-and-forget: stop is invoked before the file cleanup, and the
        // cleanup still runs while the stop is pending.
        expect(order.first, 'stop:1');
        expect(order, contains('removeVhosts:a.test'));
        expect(order, contains('removeVhosts:b.test'));
        // Never completing hangs nothing: the row removal happened.
        expect(reloads, 1);
      },
    );

    test(
      'a real cancellation commits attempted removals, keeps unstarted rows',
      () async {
        final sites = <SiteModel>[
          for (var i = 0; i < 10; i++)
            store.insert(
              SiteModel(
                domain: 's$i.test',
                rootDir: '/srv/s$i',
                siteType: 'static',
              ),
            ),
        ];
        final token = CancelToken();
        var started = 0;
        // Cancel on a microtask during the first removal, so the eight workers
        // are admitted before the cancellation is observed; the last two items
        // then never start.
        final workflow = SiteMutationWorkflow(
          store: store,
          files: _CancellingDeleteFiles(token, onRemove: () => started++),
          cli: cli,
          log: SiteLogSink(warning: warnings.add, error: errors.add),
          updateManagedHosts: (lines) async {
            hostsWrites.add(lines);
            return true;
          },
          publishSites: (sites) =>
              published.add(sites.map((s) => s.domain).toList()),
          reloadWebservers: () async => reloads++,
          phpPortFor: (_) => 9000,
        );
        final progress = <BatchProgress>[];

        final result = await workflow.deleteSitesBatch(
          sites.map((s) => s.id).toList(),
          onProgress: progress.add,
          cancel: token,
        );

        // Exactly the eight attempted sites were removed and committed; the
        // two never-started rows stay in the DB.
        expect(started, 8);
        expect(result.succeeded, 8);
        expect(result.failed, isEmpty);
        expect(result.skipped, 0);
        expect(result.cancelled, isTrue);
        expect(store.rows.keys.toList(), [sites[8].id, sites[9].id]);
        expect(store.calls.last, 'deleteAll:1,2,3,4,5,6,7,8');
        // Finalization runs exactly once even on cancel.
        expect(
          progress.where((p) => p.phase == BatchPhase.finalizing),
          hasLength(1),
        );
        expect(progress.last.phase, BatchPhase.finalizing);
        expect(published, hasLength(1));
        expect(reloads, 1);
      },
    );
  });

  group('restart coalescing', () {
    test('overlapping calls share one reload and outcome', () async {
      final gate = Completer<void>();
      final workflow = build(reload: () => gate.future);

      final first = workflow.restartWebserversCoalesced();
      final second = workflow.restartWebserversCoalesced();
      final third = workflow.restartWebserversCoalesced();
      gate.complete();
      await Future.wait([first, second, third]);

      expect(reloads, 1);
      // A later call starts a fresh run.
      await workflow.restartWebserversCoalesced();
      expect(reloads, 2);
    });

    test('a failed reload reaches every overlapping caller', () async {
      final gate = Completer<void>();
      var reloadCalls = 0;
      // Only the first reload hangs on the gate; the later call succeeds so the
      // test proves a fresh run starts instead of replaying the cached error.
      final workflow = build(
        reload: () {
          reloadCalls++;
          return reloadCalls == 1 ? gate.future : Future<void>.value();
        },
      );

      final first = workflow.restartWebserversCoalesced();
      final second = workflow.restartWebserversCoalesced();
      // Attach the expectations before the failure so neither future is
      // reported as unhandled while it waits for a listener.
      final firstExpectation = expectLater(first, throwsA(isA<StateError>()));
      final secondExpectation = expectLater(second, throwsA(isA<StateError>()));
      gate.completeError(StateError('reload failed'));
      await firstExpectation;
      await secondExpectation;
      expect(reloads, 1);

      // The next call starts new rather than replaying the cached error.
      await workflow.restartWebserversCoalesced();
      expect(reloads, 2);
    });
  });

  group('regenerate', () {
    test('per-site failure does not skip later sites or the restart', () async {
      final bad = store.insert(
        SiteModel(domain: 'bad.test', rootDir: '/srv/bad', siteType: 'proxy'),
      );
      store.insert(
        SiteModel(domain: 'ok.test', rootDir: '/srv/ok', siteType: 'static'),
      );
      files.vhostFailures.add('bad.test');
      final workflow = build();

      await workflow.regenerateAllVhosts();

      expect(files.calls, ['vhosts:bad.test:false', 'vhosts:ok.test:false']);
      expect(
        errors.single,
        contains('Failed to regenerate vhost for bad.test'),
      );
      expect(
        warnings.single,
        contains(
          'regenerateAllVhosts skipped 1 site(s) due to errors: bad.test',
        ),
      );
      expect(reloads, 1);
      expect(bad.id, isNot(0));
    });

    test('regenerateSsl throws when the cert never lands', () async {
      final seeded = store.insert(
        SiteModel(domain: 'app.test', rootDir: '/srv/app', siteType: 'static'),
      );
      files.certificateFailures.add('app.test');
      final workflow = build();

      await expectLater(
        workflow.regenerateSsl(seeded),
        throwsA(
          predicate(
            (e) => e.toString().contains(
              'Could not regenerate the SSL certificate for app.test',
            ),
          ),
        ),
      );
      expect(reloads, 0);
    });
  });
}

/// A file effect that cancels the batch on a microtask when its first vhost
/// starts, so all workers are admitted before cancellation takes effect.
final class _CancellingFiles extends _FakeFiles {
  _CancellingFiles(this.token, {required this.onStarted});

  final CancelToken token;
  final void Function() onStarted;

  @override
  Future<void> writeVhosts(SiteModel site) async {
    onStarted();
    if (site.domain == 's0.test') Future.microtask(token.cancel);
    await super.writeVhosts(site);
  }
}

/// A file effect that cancels a batch delete on a microtask during its first
/// removal, so all workers are admitted before cancellation takes effect.
final class _CancellingDeleteFiles extends _FakeFiles {
  _CancellingDeleteFiles(this.token, {required this.onRemove});

  final CancelToken token;
  final void Function() onRemove;

  @override
  Future<void> removeVhosts(SiteModel site) async {
    onRemove();
    if (site.domain == 's0.test') Future.microtask(token.cancel);
    await super.removeVhosts(site);
  }
}
