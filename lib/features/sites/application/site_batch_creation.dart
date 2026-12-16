import '../domain/batch_models.dart';
import '../domain/site_domain_utils.dart';
import '../domain/site_folders.dart';
import '../domain/site_php_option.dart';

/// The PHP app id the batch-create flow uses.
///
/// Priority is the existing one: an installed default PHP version, then the
/// first installed version. With no installed version the sites are created as
/// `static` (the empty catalog therefore also yields `static`).
String defaultBatchPhpAppId(List<SitePhpOption> options) {
  if (options.isEmpty) return 'static';
  for (final option in options) {
    if (option.isDefault) return option.appId;
  }
  return options.first.appId;
}

/// Builds one batch spec per enumerated folder.
///
/// Domain resolution and site defaults are unchanged: template substitution
/// from the folder name, PHP site type, the resolved PHP app id and SSL on.
List<BatchSiteSpec> buildBatchSiteSpecs({
  required List<SiteFolder> folders,
  required String template,
  required String phpAppId,
}) {
  return [
    for (final folder in folders)
      BatchSiteSpec(
        domain: resolveDomainFromTemplate(template, folder.name),
        rootDir: folder.path,
        siteType: 'php',
        phpAppId: phpAppId,
        useSsl: true,
      ),
  ];
}
