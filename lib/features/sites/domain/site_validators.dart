/// Pure validation and formatting rules for site records.
///
/// Plain Dart only: the provider keeps thin static delegates for its existing
/// public API, and the application workflow uses these directly so the rules
/// have one implementation.
library;

/// Validates a CLI site port. The port is interpolated into webserver
/// directives (nginx ``proxy_pass``, Apache ``RewriteRule``, Caddy
/// ``reverse_proxy``) that proxy traffic to the CLI process, so it must be a
/// sane TCP port to avoid generating broken or injectable configs.
///
/// Returns the port on success; throws [ArgumentError] otherwise.
int validateSiteCliPort(int? port) {
  if (port == null || port < 1 || port > 65535) {
    throw ArgumentError('Port must be an integer between 1 and 65535');
  }
  return port;
}

/// Validates a CLI site start command before it is persisted and used to spawn
/// a child process. A command is interpolated into ``sh -c`` / ``cmd /c`` by
/// the CLI process manager, so it must be a non-empty, trimmed string.
///
/// Returns the trimmed command on success; throws [ArgumentError] otherwise.
String validateSiteCliCommand(String? command) {
  if (command == null || command.trim().isEmpty) {
    throw ArgumentError('Start command cannot be empty');
  }
  return command.trim();
}

/// Extracts a display version like `8.2` from a PHP app id like `php82`.
///
/// The legacy code used `RegExp(r'\d+').firstMatch(phpAppId)` which yielded
/// `"82"` — and `site_table.dart` then rendered `PHP 82`. This helper inserts
/// the dot: a 2-digit run becomes `8.2`, a 3-digit run becomes `8.2.1`,
/// and an already-dotted run (`php8.2`) is passed through. Returns null when
/// the id carries no digits.
String? phpVersionFromAppId(String phpAppId) {
  final match = RegExp(r'[\d.]+').firstMatch(phpAppId);
  if (match == null) return null;
  var digits = match.group(0)!;
  if (digits.isEmpty) return null;
  // Already dotted (e.g. "8.2") — normalize away repeated/trailing dots.
  if (digits.contains('.')) {
    return digits
        .replaceAll(RegExp(r'\.+'), '.')
        .replaceFirst(RegExp(r'\.$'), '');
  }
  // Bare digit run: split into major.minor(.patch). PHP app ids in this
  // project are 2-digit (php82, php74) -> "8.2", "7.4". A 3-digit run is
  // treated as major.minor.patch (php821 -> "8.2.1").
  if (digits.length <= 1) return digits;
  if (digits.length == 2) {
    return '${digits[0]}.${digits[1]}';
  }
  final major = digits[0];
  final minor = digits[1];
  final patch = digits.substring(2);
  return '$major.$minor.$patch';
}

/// Validates a domain name to prevent config injection and path traversal.
///
/// A domain is used to build vhost/SSL file names (`<domain>.conf`,
/// `<domain>.crt`, `<domain>.key`) and is interpolated into webserver
/// directives. It must therefore be a bare hostname: no path separators, no
/// dots used as a directory component (`..`), no file extension dot-pattern,
/// and no characters that could break a directive.
///
/// Returns the domain on success; throws [ArgumentError] otherwise. This is
/// the data-layer guard used at create/batch time AND re-checked whenever a
/// stored domain is used to derive a file path (e.g. saveConfig/saveSslFile)
/// — a record that predates validation, or one mutated by another caller,
/// is re-validated before it can reach the filesystem.
String validateSiteDomain(String domain) {
  if (domain.isEmpty || domain.length > 253) {
    throw ArgumentError('Invalid domain: "$domain"');
  }
  final ok = RegExp(
    r'^[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?(\.[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?)*$',
  ).hasMatch(domain);
  if (!ok) {
    throw ArgumentError('Invalid domain: "$domain"');
  }
  return domain;
}

/// Validates a proxy target before it is interpolated into nginx
/// ``proxy_pass`` / Apache ``ProxyPass`` / Caddy ``reverse_proxy``. The value
/// must be a syntactically valid http(s) URL and must not contain any
/// character that could terminate or branch a webserver directive (newline,
/// semicolon, braces, control chars). This is the data-layer guard; the UI
/// validator is a convenience only — a stored value from before validation,
/// or any other caller, is re-checked here and again at config-generation time.
String validateSiteProxyTarget(String value) {
  if (value.isEmpty) {
    throw ArgumentError('Proxy target must not be empty');
  }
  // No whitespace/control or directive-breaking characters may appear.
  // Allowed: visible ASCII (0x21..0x7E) minus the nginx/Apache/Caddy
  // metacharacters ';', '{', '}'.
  final ok =
      RegExp(r'^[\x21-\x7E]+$').hasMatch(value) &&
      !value.contains(RegExp(r'[;{}\x00-\x1F\x7F]'));
  if (!ok) {
    throw ArgumentError(
      'Proxy target contains illegal characters (whitespace, control, '
      '";", "{", or "}")',
    );
  }
  final uri = Uri.tryParse(value);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
    throw ArgumentError('Proxy target must be a valid URL with a host');
  }
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') {
    throw ArgumentError(
      'Proxy target scheme must be http or https (got "$scheme")',
    );
  }
  return value;
}

/// Validates a site root directory before it is interpolated into nginx
/// ``root "..."`` / Apache ``DocumentRoot "..."`` / Caddy ``root * "..."``.
/// A double quote, newline, or other control character could terminate the
/// quoted directive and inject a new webserver directive, so they are
/// rejected here at the data layer (the UI's existsSync check is a
/// convenience only). Windows MAX_PATH is 260; we cap at 248 to leave room
/// for appended segments.
String validateSiteRootDir(String value) {
  if (value.isEmpty) {
    throw ArgumentError('Root directory must not be empty');
  }
  if (value.length > 248) {
    throw ArgumentError('Root directory path is too long (max 248)');
  }
  // Reject any character that could break out of the double-quoted
  // directive: double-quote, backtick, or any control char (newline, CR,
  // tab, NUL, ...).
  if (value.contains(RegExp(r'["`\x00-\x1F\x7F]'))) {
    throw ArgumentError(
      'Root directory contains illegal characters (quotes, backtick, or '
      'control characters)',
    );
  }
  return value;
}
