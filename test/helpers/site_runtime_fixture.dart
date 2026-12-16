import 'dart:async';

import 'package:dev_stack/features/sites/domain/site_model.dart';
import 'package:dev_stack/features/sites/domain/site_runtime.dart';
import 'package:dev_stack/features/sites/presentation/providers/sites_controller.dart';
import 'package:flutter_riverpod/misc.dart' show Override;

/// A [SiteRuntime] that records intent and never touches a process or a file.
///
/// Layout and widget tests only need the runtime slot bound: the table reads
/// `isSiteRunning` synchronously and the logs modal reads its buffer. Starting
/// from an empty buffer and a stopped site keeps those tests deterministic.
final class FakeSiteRuntime implements SiteRuntime {
  FakeSiteRuntime({Iterable<int> running = const [], this.buffer = const []})
    : _running = {...running};

  final Set<int> _running;
  final List<String> buffer;
  final StreamController<int> _status = StreamController<int>.broadcast();
  final StreamController<String> _logs = StreamController<String>.broadcast();

  int startCalls = 0;
  int stopCalls = 0;
  int restartCalls = 0;
  final List<String> openedTerminals = [];
  final List<String> openedLogFiles = [];

  @override
  Stream<int> get statusStream => _status.stream;

  @override
  bool isSiteRunning(int siteId) => _running.contains(siteId);

  @override
  Future<bool> startSite(SiteModel site) async {
    startCalls++;
    _running.add(site.id);
    _status.add(site.id);
    return true;
  }

  @override
  Future<bool> stopSite(int siteId) async {
    stopCalls++;
    _running.remove(siteId);
    _status.add(siteId);
    return true;
  }

  @override
  Future<bool> restartSite(SiteModel site) async {
    restartCalls++;
    _status.add(site.id);
    return true;
  }

  @override
  List<String> getLogBuffer(int siteId) => List<String>.from(buffer);

  @override
  Stream<String> getLogStream(int siteId) => _logs.stream;

  @override
  void clearLogs(int siteId) {}

  @override
  Future<void> openLogFile(String domain) async {
    openedLogFiles.add(domain);
  }

  @override
  Future<void> openTerminal(SiteModel site) async {
    openedTerminals.add(site.domain);
  }

  /// Closes the controller streams; widgets under test must be unmounted first.
  Future<void> dispose() async {
    await _status.close();
    await _logs.close();
  }
}

/// Binds the Sites runtime slot to a [FakeSiteRuntime] for widget-only tests.
List<Override> siteRuntimeOverrides([FakeSiteRuntime? runtime]) => [
  siteRuntimeProvider.overrideWithValue(runtime ?? FakeSiteRuntime()),
];
