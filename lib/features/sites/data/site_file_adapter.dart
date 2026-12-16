import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/config/app_config.dart';
import '../../../core/config/caddy_config_builder.dart';
import '../../../core/config/webserver_bind_policy.dart';
import '../../../core/services/ssl_service.dart';
import '../domain/site_effects.dart';
import '../domain/site_model.dart';
import '../domain/site_validators.dart';
import 'site_paths.dart';

/// The `dart:io` adapter behind [SiteFileEffects].
///
/// It owns vhost generation, certificate file checks, the settings-driven bind
/// policy and the cleanup order. The workflow supplies the site record and the
/// SSL settings snapshot; this adapter reads and writes the files.
final class SiteFileAdapter implements SiteFileEffects {
  const SiteFileAdapter({required this.ssl, required this.readAllowLanAccess});

  final SslService ssl;

  /// Reads the current `allowLanAccess` setting when a vhost is generated.
  final Future<bool> Function() readAllowLanAccess;

  @override
  Future<bool> hasCertificate(String domain) async {
    final certFile = File(ssl.getSiteCertPath(domain));
    final keyFile = File(ssl.getSiteKeyPath(domain));
    return certFile.existsSync() && keyFile.existsSync();
  }

  @override
  Future<void> generateCertificate(String domain, {required bool force}) =>
      ssl.generateSiteCert(domain, force: force);

  @override
  Future<void> removeCertificate(String domain) async {
    final certDir = Directory(ssl.getSiteCertDir(domain));
    if (certDir.existsSync()) await certDir.delete(recursive: true);
  }

  @override
  Future<void> removeVhosts(SiteModel site) async {
    for (final type in siteEditableWebserverTypes) {
      final file = File(siteVhostConfigPath(type, site.domain));
      if (file.existsSync()) await file.delete();
    }

    // Remove SSL directory
    final certDir = Directory(ssl.getSiteCertDir(site.domain));
    if (certDir.existsSync()) await certDir.delete(recursive: true);

    // Remove logs directory
    final logsDir = Directory(siteLogsDirFor(site.domain));
    if (logsDir.existsSync()) await logsDir.delete(recursive: true);
  }

  @override
  Future<void> writeVhosts(SiteModel site) async {
    // Re-validate stored rootDir: records may predate the data-layer guard, so
    // a stored path with a quote/newline can never reach a vhost directive.
    // Proxy sites do not have a local document root, so rootDir may be empty.
    if (site.siteType == 'proxy') {
      if (site.rootDir.isNotEmpty) {
        validateSiteRootDir(site.rootDir);
      }
    } else {
      validateSiteRootDir(site.rootDir);
    }
    final rootDirUnix = site.rootDir.replaceAll('\\', '/');
    final allowLanAccess = await readAllowLanAccess();

    // Ensure directories exist
    final nginxDir = Directory(p.join(AppConfig.vhostsDir, 'nginx'));
    if (!nginxDir.existsSync()) await nginxDir.create(recursive: true);

    final apacheDir = Directory(p.join(AppConfig.vhostsDir, 'apache'));
    if (!apacheDir.existsSync()) await apacheDir.create(recursive: true);

    final caddyDir = Directory(p.join(AppConfig.vhostsDir, 'caddy'));
    if (!caddyDir.existsSync()) await caddyDir.create(recursive: true);

    // Ensure logs directory exists
    final logsDir = Directory(siteLogsDirFor(site.domain));
    if (!logsDir.existsSync()) await logsDir.create(recursive: true);
    final logsPathUnix = logsDir.path.replaceAll('\\', '/');

    // --- 1. Nginx Vhost ---
    final nginxVhostFile = File(p.join(nginxDir.path, '${site.domain}.conf'));

    String buildNginxServer(int port, {bool ssl = false}) {
      final listen = WebserverBindPolicy.nginxListen(
        port,
        allowLanAccess: allowLanAccess,
        ssl: ssl,
      );
      String config = 'server {\n';
      config += '    listen $listen;\n';
      config += '    server_name ${site.domain};\n';
      config += '\n';
      config += '    client_max_body_size 512M;\n';
      config += '    send_timeout 1800;\n';
      config += '    proxy_read_timeout 1800;\n';

      // CLI sites proxy to a spawned process on site.port, so they (like
      // proxy sites) do not have a local document root.
      if (site.siteType != 'proxy' && site.siteType != 'cli') {
        config += '    root "$rootDirUnix";\n';
        config += '    index index.php index.html;\n';
      }

      if (ssl) {
        final certPath = this.ssl
            .getSiteCertPath(site.domain)
            .replaceAll('\\', '/');
        final keyPath = this.ssl
            .getSiteKeyPath(site.domain)
            .replaceAll('\\', '/');
        config += '\n';
        config += '    ssl_certificate      "$certPath";\n';
        config += '    ssl_certificate_key  "$keyPath";\n';
        config += '    ssl_session_cache    shared:SSL:1m;\n';
        config += '    ssl_session_timeout  5m;\n';
        config += '    ssl_ciphers  HIGH:!aNULL:!MD5;\n';
        config += '    ssl_prefer_server_ciphers  on;\n';
      }

      config += '\n';
      config += '    access_log "$logsPathUnix/nginx_access.log";\n';
      config += '    error_log "$logsPathUnix/nginx_error.log";\n';
      config += '\n';

      if (site.siteType == 'proxy') {
        // Re-validate stored value: records may predate the data-layer guard.
        final safeTarget = validateSiteProxyTarget(site.proxyTarget ?? '');
        config += '    location / {\n';
        config += '        proxy_pass $safeTarget;\n';
        config += '        proxy_set_header Host \$host;\n';
        config += '        proxy_set_header X-Real-IP \$remote_addr;\n';
        config += '        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;\n';
        config += '        proxy_set_header X-Forwarded-Proto \$scheme;\n';
        config += '    }\n';
      } else if (site.siteType == 'cli') {
        // CLI sites reverse-proxy to the spawned process on site.port.
        config += '    location / {\n';
        config += '        proxy_pass http://127.0.0.1:${site.port};\n';
        config += '        proxy_http_version 1.1;\n';
        config += '        proxy_set_header Upgrade \$http_upgrade;\n';
        config += '        proxy_set_header Connection "upgrade";\n';
        config += '        proxy_set_header Host \$host;\n';
        config += '        proxy_set_header X-Real-IP \$remote_addr;\n';
        config += '        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;\n';
        config += '        proxy_set_header X-Forwarded-Proto \$scheme;\n';
        config += '        proxy_read_timeout 86400s;\n';
        config += '        proxy_send_timeout 86400s;\n';
        config += '    }\n';
      } else {
        config += '    location / {\n';
        if (site.siteType == 'php') {
          config +=
              '        try_files \$uri \$uri/ /index.php?\$query_string;\n';
        } else {
          // Static sites: fall back to 404 (no PHP handler configured)
          config += '        try_files \$uri \$uri/ =404;\n';
        }
        config += '    }\n';

        if (site.siteType == 'php') {
          config += '\n';
          config += '    location ~ \\.php\$ {\n';
          config += '        fastcgi_pass 127.0.0.1:${site.phpPort};\n';
          config += '        fastcgi_index index.php;\n';
          config += '        include fastcgi_params;\n';
          config += '        fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;\n';
          config += '        fastcgi_read_timeout 1800;\n';
          config += '    }\n';
        }
      }

      config += '}\n';
      return config;
    }

    String nginxConfig = buildNginxServer(80);
    if (site.useSsl) {
      nginxConfig += '\n${buildNginxServer(443, ssl: true)}';
    }
    await nginxVhostFile.writeAsString(nginxConfig);

    // --- 2. Apache Vhost ---
    final apacheVhostFile = File(p.join(apacheDir.path, '${site.domain}.conf'));

    String buildApacheServer(int port, {bool ssl = false}) {
      final virtualHost = WebserverBindPolicy.apacheVirtualHost(
        port,
        allowLanAccess: allowLanAccess,
      );
      String config = '<VirtualHost $virtualHost>\n';
      config += '    ServerName ${site.domain}\n';

      // CLI sites reverse-proxy to a spawned process, so (like proxy sites)
      // they have no local DocumentRoot.
      if (site.siteType != 'proxy' && site.siteType != 'cli') {
        config += '    DocumentRoot "$rootDirUnix"\n';
      }

      if (ssl) {
        final certPath = this.ssl
            .getSiteCertPath(site.domain)
            .replaceAll('\\', '/');
        final keyPath = this.ssl
            .getSiteKeyPath(site.domain)
            .replaceAll('\\', '/');
        config += '    SSLEngine on\n';
        config += '    SSLCertificateFile "$certPath"\n';
        config += '    SSLCertificateKeyFile "$keyPath"\n';
      }

      config += '\n';
      config += '    CustomLog "$logsPathUnix/apache_access.log" combined\n';
      config += '    ErrorLog "$logsPathUnix/apache_error.log"\n';
      config += '\n';

      if (site.siteType == 'proxy') {
        // Re-validate stored value: records may predate the data-layer guard.
        final safeTarget = validateSiteProxyTarget(site.proxyTarget ?? '');
        config += '    ProxyPreserveHost On\n';
        config += '    ProxyRequests Off\n';
        // Normalize trailing slash to avoid double-slash when the user enters a
        // proxy target that already ends with '/' (e.g. http://host:3000/)
        final normalizedTarget = safeTarget.endsWith('/')
            ? safeTarget
            : '$safeTarget/';
        config += '    ProxyPass / $normalizedTarget\n';
        config += '    ProxyPassReverse / $normalizedTarget\n';
      } else if (site.siteType == 'cli') {
        // CLI sites reverse-proxy (with WebSocket support) to the spawned
        // process on site.port.
        config += '    RewriteEngine On\n';
        config += '    RewriteCond %{HTTP:Upgrade} =websocket [NC]\n';
        config +=
            '    RewriteRule /(.*) ws://127.0.0.1:${site.port}/\$1 [P,L]\n';
        config += '    RewriteCond %{HTTP:Upgrade} !=websocket [NC]\n';
        config +=
            '    RewriteRule /(.*) http://127.0.0.1:${site.port}/\$1 [P,L]\n';
        config += '    ProxyPassReverse / http://127.0.0.1:${site.port}/\n';
      } else {
        config += '    <Directory "$rootDirUnix">\n';
        config += '        Options Indexes FollowSymLinks\n';
        config += '        AllowOverride All\n';
        config += '        Require all granted\n';
        config += '    </Directory>\n';

        if (site.siteType == 'php') {
          config += '\n';
          config += '    <FilesMatch \\.php\$>\n';
          config +=
              '        SetHandler "proxy:fcgi://127.0.0.1:${site.phpPort}"\n';
          config += '    </FilesMatch>\n';
        }
      }

      config += '</VirtualHost>\n';
      return config;
    }

    String apacheConfig = buildApacheServer(80);
    if (site.useSsl) {
      apacheConfig += '\n<IfModule mod_ssl.c>\n';
      apacheConfig += buildApacheServer(443, ssl: true);
      apacheConfig += '</IfModule>\n';
    }
    await apacheVhostFile.writeAsString(apacheConfig);

    // --- 3. Caddy Vhost ---
    final caddyVhostFile = File(siteVhostConfigPath('caddy', site.domain));
    final certPath = site.useSsl ? ssl.getSiteCertPath(site.domain) : null;
    final keyPath = site.useSsl ? ssl.getSiteKeyPath(site.domain) : null;
    final safeTarget = site.siteType == 'proxy'
        ? validateSiteProxyTarget(site.proxyTarget ?? '')
        : null;
    final caddyConfig = CaddyConfigBuilder.siteConfig(
      domain: validateSiteDomain(site.domain),
      bindAddress: WebserverBindPolicy.caddyBind(
        allowLanAccess: allowLanAccess,
      ),
      rootDir: rootDirUnix,
      siteType: site.siteType,
      phpPort: site.phpPort,
      proxyTarget: safeTarget,
      cliPort: site.port,
      useSsl: site.useSsl,
      certPath: certPath,
      keyPath: keyPath,
      accessLogPath: p.join(logsDir.path, 'caddy_access.log'),
    );
    await caddyVhostFile.writeAsString(caddyConfig);
  }
}
