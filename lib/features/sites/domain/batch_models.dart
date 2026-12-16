/// Input describing one site to create in a batch.
///
/// The generic batch progress, result and cancellation values live in
/// `lib/shared/utils/batch_models.dart`; only the site-specific input stays
/// with the Sites feature.
class BatchSiteSpec {
  final String domain;
  final String rootDir;
  final String siteType;
  final String? phpAppId;
  final bool useSsl;

  const BatchSiteSpec({
    required this.domain,
    required this.rootDir,
    required this.siteType,
    this.phpAppId,
    this.useSsl = false,
  });
}
