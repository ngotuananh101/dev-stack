import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/config/app_config.dart';
import '../domain/site_validators.dart';

/// The webserver config types the Sites editor reads and writes.
///
/// This is the one expression of the list: the editor adapter, the vhost
/// adapter and the provider's existing static API all read it here.
const Set<String> siteEditableWebserverTypes = {'nginx', 'apache', 'caddy'};

/// Resolves one editable vhost file under the managed vhosts directory.
///
/// The stored domain is re-validated before it can become a file name, so a
/// stale or externally-mutated record cannot escape the vhosts directory.
String siteVhostConfigPath(String type, String domain) {
  validateSiteDomain(domain);
  if (!siteEditableWebserverTypes.contains(type)) {
    throw ArgumentError('Unsupported webserver config type: $type');
  }
  return p.join(AppConfig.vhostsDir, type, '$domain.conf');
}

/// The per-site logs directory.
String siteLogsDirFor(String domain) => siteLogsDirForBase(domain);

/// The per-site logs directory under an optional base, for tests.
String siteLogsDirForBase(String domain, {String? baseDir}) =>
    p.join(baseDir ?? AppConfig.baseDir, 'logs', domain);

/// Absolute path of one of a site's log files.
///
/// Kept next to the log reader so the UI never has to know where each
/// webserver puts its logs. Unknown ids fall back to the nginx access log.
File siteLogFileFor(
  String domain,
  String logId, {
  String? baseDir,
  String? logsDir,
}) {
  final siteLogsDir = siteLogsDirForBase(domain, baseDir: baseDir);
  final globalLogsDir = logsDir ?? AppConfig.logsDir;
  switch (logId) {
    case 'nginx_error':
      return File(p.join(siteLogsDir, 'nginx_error.log'));
    case 'apache_access':
      return File(p.join(siteLogsDir, 'apache_access.log'));
    case 'apache_error':
      return File(p.join(siteLogsDir, 'apache_error.log'));
    case 'caddy_access':
      return File(p.join(siteLogsDir, 'caddy_access.log'));
    case 'caddy_error':
      return File(p.join(globalLogsDir, 'caddy_error.log'));
    case 'nginx_access':
    default:
      return File(p.join(siteLogsDir, 'nginx_access.log'));
  }
}
