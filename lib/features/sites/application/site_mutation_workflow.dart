import 'dart:async';

import '../../../shared/utils/batch_models.dart';
import '../../../shared/utils/bounded_runner.dart';
import '../domain/batch_models.dart';
import '../domain/site_effects.dart';
import '../domain/site_model.dart';
import '../domain/site_store.dart';
import '../domain/site_validators.dart';

/// Owns the order and error semantics of single and batch site mutations.
///
/// Plain Dart: storage, config/certificate files, the managed hosts block,
/// webserver restarts, state publication and the CLI lifecycle are injected
/// typed capabilities. The workflow never touches SQLite, `dart:io`, Flutter or
/// a provider, and it keeps one execution path for the provider's existing
/// entry points.
///
/// The single and batch paths deliberately stay asymmetric: a single create
/// rolls its row back when its configuration fails, while a batch keeps
/// attempted failures and removes only the rows whose configuration never
/// started. A single delete removes the row before its best-effort file
/// cleanup; a batch delete commits only the rows whose files were removed.
final class SiteMutationWorkflow {
  SiteMutationWorkflow({
    required this.store,
    required this.files,
    required this.cli,
    required this.log,
    required this.updateManagedHosts,
    required this.publishSites,
    required this.reloadWebservers,
    required this.phpPortFor,
  });

  final SiteStore store;
  final SiteFileEffects files;
  final SiteCliLifecycle cli;
  final SiteLogSink log;

  /// Replaces the PONTA-managed hosts block with these `127.0.0.1 <domain>`
  /// lines and reports whether the write succeeded.
  final Future<bool> Function(List<String> domainLines) updateManagedHosts;

  /// Publishes the stored rows so the provider state reflects the database.
  final void Function(List<SiteModel>) publishSites;

  /// Reloads every installed webserver, rethrowing a failed reload. Restart
  /// coalescing is owned here so overlapping calls share one run and outcome.
  final Future<void> Function() reloadWebservers;

  /// Resolves the PHP-FPM port for a PHP app id.
  final int Function(String phpAppId) phpPortFor;

  /// Coalesces overlapping webserver restarts. Without this, a batch create or
  /// a rapid sequence of add/edit/delete calls would spawn several concurrent
  /// restart loops on the same webservers — racing for ports and thrashing the
  /// process tree. The first caller does the work; concurrent callers await the
  /// same future and get the same outcome.
  Completer<void>? _restartCompleter;

  int _safePhpPort(String? phpAppId) {
    if (phpAppId == null) return 9000;
    return phpPortFor(phpAppId);
  }

  Future<void> addSite({
    required String domain,
    required String rootDir,
    required String siteType,
    String? phpAppId,
    String? proxyTarget,
    String? command,
    int? port,
    bool autoStart = false,
    required bool useSsl,
    bool restartWebserver = true,
  }) async {
    var validDomain = true;
    try {
      validateSiteDomain(domain);
    } on ArgumentError {
      validDomain = false;
    }
    if (!validDomain) {
      throw ArgumentError('Invalid domain name: $domain');
    }

    // rootDir is interpolated into a double-quoted webserver directive; reject
    // any character that could break out of it before it reaches storage or a
    // generated vhost file.
    // Proxy sites forward traffic to an upstream target and do not have a
    // local document root, so rootDir is optional and may be empty.
    if (siteType == 'proxy') {
      if (rootDir.isNotEmpty) {
        validateSiteRootDir(rootDir);
      }
      // proxyTarget is interpolated into webserver config; validate before it
      // reaches storage or a generated vhost file.
      validateSiteProxyTarget(proxyTarget ?? '');
    } else {
      validateSiteRootDir(rootDir);
    }

    // CLI sites proxy to a spawned command on [port]; validate the command and
    // port before they are persisted or interpolated into a vhost directive.
    if (siteType == 'cli') {
      validateSiteCliCommand(command);
      validateSiteCliPort(port);
    }

    String? phpVersion;
    int? phpPort;

    if (siteType == 'php' && phpAppId != null) {
      phpVersion = phpVersionFromAppId(phpAppId) ?? '82';
      phpPort = _safePhpPort(phpAppId);
    }

    final site = store.insert(
      SiteModel(
        domain: domain,
        rootDir: rootDir,
        siteType: siteType,
        phpVersion: phpVersion,
        phpPort: phpPort,
        proxyTarget: proxyTarget,
        command: command,
        port: port,
        autoStart: autoStart,
        useSsl: useSsl,
        createdAt: DateTime.now(),
      ),
    );

    try {
      if (useSsl) {
        await _generateSslWithRetry(site);
      }

      // Generate Vhost files
      await files.writeVhosts(site);
    } catch (e) {
      // The site row was already persisted, but its vhost/cert generation
      // failed — rolling back the row keeps the DB in sync with the
      // filesystem so the user can retry cleanly instead of being left with
      // an orphaned record that has no vhost file.
      store.deleteAll([site.id]);
      rethrow;
    }

    await _finalize(restartWebserver: restartWebserver);

    // Start the CLI process now if auto-start was requested. The vhost config
    // (which reverse-proxies to site.port) is already in place after
    // _finalize above, so the webserver restart that just ran will route to
    // the freshly spawned process.
    if (site.siteType == 'cli' && site.autoStart) {
      unawaited(
        cli.startSite(site).catchError((e) {
          log.error('Auto-start failed for ${site.domain}: $e');
          return false;
        }),
      );
    }
  }

  /// Generates the cert for [site] and retries once immediately if the cert or
  /// key file is missing after mkcert returns. Returns whether both files exist
  /// afterwards; callers decide what a missing certificate means for them.
  Future<bool> _ensureSslCert(SiteModel site, {bool force = false}) async {
    await files.generateCertificate(site.domain, force: force);
    if (!await files.hasCertificate(site.domain)) {
      log.warning('Certificate missing for ${site.domain}, retrying once...');
      await files.generateCertificate(site.domain, force: true);
    }
    return files.hasCertificate(site.domain);
  }

  /// Generates the SSL cert for [site]; retries once immediately if the cert or
  /// key file is missing after mkcert returns. Disables SSL on the site (and
  /// persists that) if generation still fails.
  Future<void> _generateSslWithRetry(SiteModel site) async {
    if (await _ensureSslCert(site)) return;

    log.error('Failed to generate SSL for ${site.domain}, disabling SSL');
    site.useSsl = false;
    store.update(site);
  }

  /// Creates many sites efficiently: persists all new sites in one transaction,
  /// then generates SSL + vhost files in bounded parallel, then finalizes once
  /// (hosts write + state refresh + single webserver restart). Duplicate domains
  /// (already in DB or within [specs]) are skipped. Honors [cancel].
  Future<BatchResult> addSitesBatch(
    List<BatchSiteSpec> specs, {
    void Function(BatchProgress)? onProgress,
    CancelToken? cancel,
  }) async {
    // Determine which specs are new (skip duplicates by domain).
    final existingDomains = store.list().map((s) => s.domain).toSet();
    final seen = <String>{};
    var toCreate = <SiteModel>[];
    var skipped = 0;

    for (final spec in specs) {
      if (!_isValidDomain(spec.domain) ||
          existingDomains.contains(spec.domain) ||
          !seen.add(spec.domain)) {
        skipped++;
        continue;
      }

      // Batch create does not support proxy sites: a proxy site needs a
      // per-site proxyTarget (and validateProxyTarget on it), and
      // BatchSiteSpec carries none. Rather than persist a proxy row with a
      // null target that would then fail vhost generation and orphan itself,
      // skip proxy specs explicitly so the caller sees them as skipped.
      if (spec.siteType == 'proxy') {
        skipped++;
        continue;
      }

      // rootDir is interpolated into webserver config; skip specs whose root
      // would break out of the quoted directive rather than persisting them.
      try {
        validateSiteRootDir(spec.rootDir);
      } catch (_) {
        skipped++;
        continue;
      }

      String? phpVersion;
      int? phpPort;
      if (spec.siteType == 'php' && spec.phpAppId != null) {
        phpVersion = phpVersionFromAppId(spec.phpAppId!) ?? '82';
        phpPort = _safePhpPort(spec.phpAppId);
      }

      toCreate.add(
        SiteModel(
          domain: spec.domain,
          rootDir: spec.rootDir,
          siteType: spec.siteType,
          phpVersion: phpVersion,
          phpPort: phpPort,
          useSsl: spec.useSsl,
          createdAt: DateTime.now(),
        ),
      );
    }

    // Persist all new sites in one transaction.
    if (toCreate.isNotEmpty) {
      toCreate = store.insertAll(toCreate);
    }

    // Fan out SSL + vhost generation (bounded).
    final total = toCreate.length;
    var completed = 0;
    final failed = <String>[];

    final handled = await runBounded<SiteModel, bool>(toCreate, 8, (
      site,
      index,
    ) async {
      try {
        if (site.useSsl) {
          await _generateSslWithRetry(site);
        }
        await files.writeVhosts(site);
        return true;
      } catch (e) {
        log.error('Batch create failed for ${site.domain}: $e');
        failed.add(site.domain);
        return false;
      } finally {
        completed++;
        onProgress?.call(
          BatchProgress(
            current: completed,
            total: total,
            currentLabel: site.domain,
            phase: BatchPhase.processing,
          ),
        );
      }
    }, cancel: cancel);

    // Sites are persisted before their vhost/SSL files are generated (the
    // generation reads the row back). A cancel leaves the never-started ones
    // as database rows with no vhost and no certificate — a domain that
    // appears in the list but serves nothing. Remove exactly those: started
    // sites have either completed or failed and are reported through
    // [failed], so they stay.
    final unstarted = <SiteModel>[];
    for (var i = 0; i < toCreate.length; i++) {
      if (handled[i] == null) unstarted.add(toCreate[i]);
    }
    if (unstarted.isNotEmpty) {
      final ids = unstarted.map((s) => s.id).toList();
      store.deleteAll(ids);
      log.warning(
        'Batch create cancelled: rolled back ${ids.length} site(s) whose '
        'configuration was never generated',
      );
    }

    // Finalize once (even on cancel — reflect what was actually created).
    onProgress?.call(
      BatchProgress(
        current: completed,
        total: total,
        currentLabel: '',
        phase: BatchPhase.finalizing,
      ),
    );
    await _finalize();

    return BatchResult(
      succeeded: completed - failed.length,
      skipped: skipped + unstarted.length,
      failed: failed,
      cancelled: cancel?.isCancelled ?? false,
    );
  }

  Future<void> updateSite({
    required int id,
    required String domain,
    required String rootDir,
    required String siteType,
    String? phpAppId,
    String? proxyTarget,
    String? command,
    int? port,
    bool autoStart = false,
    required bool useSsl,
  }) async {
    final oldSite = store.get(id);
    if (oldSite == null) return;

    if (siteType == 'proxy') {
      validateSiteProxyTarget(proxyTarget ?? '');
      if (rootDir.isNotEmpty) {
        validateSiteRootDir(rootDir);
      }
    } else {
      validateSiteRootDir(rootDir);
    }

    // CLI sites proxy to a spawned command on [port]; validate the command and
    // port before they are persisted or interpolated into a vhost directive.
    if (siteType == 'cli') {
      validateSiteCliCommand(command);
      validateSiteCliPort(port);
    }

    // Remove old vhost files if domain changed
    if (oldSite.domain != domain) {
      await files.removeVhosts(oldSite);
    }

    String? phpVersion;
    int? phpPort;

    if (siteType == 'php' && phpAppId != null) {
      phpVersion = phpVersionFromAppId(phpAppId) ?? '82';
      phpPort = _safePhpPort(phpAppId);
    }

    final updatedSite = SiteModel(
      id: id,
      domain: domain,
      rootDir: rootDir,
      siteType: siteType,
      phpVersion: phpVersion,
      phpPort: phpPort,
      proxyTarget: proxyTarget,
      command: command,
      port: port,
      autoStart: autoStart,
      useSsl: useSsl,
      createdAt: oldSite.createdAt,
    );

    // SSL before persistence: a site must never be stored with `useSsl: true`
    // while its certificate is missing. `generateSiteCert` no longer reports
    // failure as success, so check the files it was supposed to write and fall
    // back to plain HTTP instead of writing a vhost that cannot serve TLS.
    var sslReady = false;
    if (useSsl) {
      sslReady = await _ensureSslCert(updatedSite);
      if (!sslReady) {
        log.error(
          'Failed to generate SSL for $domain, keeping the site on HTTP',
        );
        updatedSite.useSsl = false;
      }
    }

    store.update(updatedSite);

    if (!useSsl && oldSite.useSsl && oldSite.domain == domain) {
      // SSL was toggled off and the domain didn't change (a domain change is
      // already handled by _removeVhostFiles above). Clean up the stale cert
      // files for the current domain so they don't linger or get reused when
      // SSL is later re-enabled.
      try {
        await files.removeCertificate(domain);
      } catch (e) {
        log.warning('Could not remove SSL cert for $domain: $e');
      }
    }

    // Generate/Update Vhost files
    await files.writeVhosts(updatedSite);

    await _finalize();

    // Restart the CLI process if this is an auto-start CLI site. The vhost
    // config was just regenerated, so a fresh process ensures the webserver
    // routes to the current command/port.
    if (updatedSite.siteType == 'cli' && updatedSite.autoStart) {
      unawaited(
        cli.restartSite(updatedSite).catchError((e) {
          log.error('Auto-start failed for ${updatedSite.domain}: $e');
          return false;
        }),
      );
    }
  }

  Future<void> deleteSite(int id, {bool restartWebserver = true}) async {
    final site = store.get(id);

    if (site != null) {
      // Stop the CLI process before tearing down files/DB so its open log file
      // handle is released and we don't leave a worker running after the site
      // record is gone.
      if (site.siteType == 'cli') {
        unawaited(cli.stopSite(site.id));
      }

      // Delete the DB row FIRST so a locked log/cert file can never block the
      // deletion: the site always disappears from the app, and a leftover
      // file is benign (cleared on a later regen or manually). The previous
      // order (files → DB) could leave the site fully in place — row +
      // routing hosts entry — when a file delete threw.
      store.deleteAll([id]);

      try {
        await files.removeVhosts(site);
      } catch (e) {
        log.warning(
          'Site $id deleted but some vhost/cert/log files could '
          'not be removed (they may be in use): $e',
        );
      }

      await _finalize(restartWebserver: restartWebserver);
    }
  }

  /// Deletes many sites efficiently: removes vhost/ssl/logs files in bounded
  /// parallel, deletes all rows in one transaction, then finalizes once.
  /// Honors [cancel] (already-deleted sites stay deleted).
  Future<BatchResult> deleteSitesBatch(
    List<int> ids, {
    void Function(BatchProgress)? onProgress,
    CancelToken? cancel,
  }) async {
    final sites = <SiteModel>[];
    for (final id in ids) {
      final site = store.get(id);
      if (site != null) sites.add(site);
    }

    final total = sites.length;
    var completed = 0;
    final failed = <String>[];
    final removedIds = <int>[];

    await runBounded<SiteModel, void>(sites, 8, (site, index) async {
      try {
        // Stop the CLI process before tearing down files/DB so its open log
        // file handle is released and we don't leave a worker running.
        // Fire-and-forget, as the original batch path did: a slow stop must
        // not hold up the file cleanup, and its failure must not retain the
        // row (stopping is best-effort; the process manager reports errors).
        if (site.siteType == 'cli') {
          unawaited(cli.stopSite(site.id));
        }
        await files.removeVhosts(site);
        removedIds.add(site.id);
      } catch (e) {
        log.error('Batch delete failed for ${site.domain}: $e');
        failed.add(site.domain);
      } finally {
        completed++;
        onProgress?.call(
          BatchProgress(
            current: completed,
            total: total,
            currentLabel: site.domain,
            phase: BatchPhase.processing,
          ),
        );
      }
    }, cancel: cancel);

    // Delete DB rows for successfully removed sites in one transaction.
    if (removedIds.isNotEmpty) {
      store.deleteAll(removedIds);
    }

    onProgress?.call(
      BatchProgress(
        current: completed,
        total: total,
        currentLabel: '',
        phase: BatchPhase.finalizing,
      ),
    );
    await _finalize();

    return BatchResult(
      succeeded: removedIds.length,
      skipped: 0,
      failed: failed,
      cancelled: cancel?.isCancelled ?? false,
    );
  }

  /// Rewrites one already-generated certificate for [site]. Throws the existing
  /// exception when the regeneration never wrote both files.
  Future<void> regenerateSsl(SiteModel site) async {
    final present = await _ensureSslCert(site, force: true);
    if (!present) {
      // Do not restart the webservers around a certificate that was never
      // written: the vhost keeps referencing the previous files, and the UI
      // must be told the regeneration failed.
      throw Exception(
        'Could not regenerate the SSL certificate for ${site.domain}',
      );
    }
    await restartWebserversCoalesced();
  }

  /// Rewrites every generated site vhost and then restarts webservers once.
  /// Used when the LAN bind policy changes.
  ///
  /// One bad site (e.g. a stale proxy target that no longer passes
  /// validateProxyTarget) must not abort regeneration for every other site:
  /// failures are logged and later sites and the restart still run. A failure
  /// of the restart itself propagates.
  Future<void> regenerateAllVhosts({bool restartWebserver = true}) async {
    final sites = store.list();

    final failed = <String>[];
    for (final site in sites) {
      try {
        await files.writeVhosts(site);
      } catch (e) {
        failed.add(site.domain);
        log.error('Failed to regenerate vhost for ${site.domain}: $e');
      }
    }
    if (failed.isNotEmpty) {
      log.warning(
        'regenerateAllVhosts skipped ${failed.length} site(s) due to errors: '
        '${failed.join(', ')}',
      );
    }

    if (restartWebserver) {
      await restartWebserversCoalesced();
    }
  }

  /// Coalesced webserver restart, with the existing error contract: concurrent
  /// callers share one run, and a failed reload is rethrown to every caller.
  Future<void> restartWebserversCoalesced() async {
    // Coalesce overlapping calls: if a restart is already in flight, wait for
    // it instead of starting a second concurrent loop over the same servers.
    final existing = _restartCompleter;
    if (existing != null) {
      await existing.future;
      return;
    }
    final completer = _restartCompleter = Completer<void>();
    try {
      await reloadWebservers();
      completer.complete();
    } catch (e, st) {
      completer.completeError(e, st);
      rethrow;
    } finally {
      // Only clear once the future has resolved so callers that arrived during
      // the run got the same result; a fresh call after this point starts new.
      if (identical(_restartCompleter, completer)) {
        _restartCompleter = null;
      }
    }
  }

  /// Shared finalization run once after site changes: rewrite the hosts file,
  /// refresh provider state from the DB, and restart webservers.
  Future<void> _finalize({bool restartWebserver = true}) async {
    final domainLines = store
        .list()
        .map((s) => '127.0.0.1 ${s.domain}')
        .toList();
    final hostsOk = await updateManagedHosts(domainLines);
    if (!hostsOk) {
      // Don't throw — batch paths must keep going so partial work still takes
      // effect. But surface the failure loudly so the user knows their domains
      // won't resolve until the hosts file is written (e.g. UAC was declined).
      log.error(
        'Failed to update the Windows hosts file (UAC declined or not admin?). '
        'Sites were created but their domains will not resolve until this is '
        'fixed. Re-run the operation as admin or approve the UAC prompt.',
      );
    }
    publishSites(store.list());
    if (restartWebserver) {
      await restartWebserversCoalesced();
    }
  }

  bool _isValidDomain(String domain) {
    try {
      validateSiteDomain(domain);
      return true;
    } on ArgumentError {
      return false;
    }
  }
}
