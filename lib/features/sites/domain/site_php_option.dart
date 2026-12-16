/// One installed PHP app the Sites forms and batch planner can choose.
///
/// Plain Dart: composition maps the Apps catalog onto this value, so the sites
/// forms never import the Apps provider or its model.
final class SitePhpOption {
  const SitePhpOption({
    required this.appId,
    required this.name,
    required this.isDefault,
  });

  final String appId;
  final String name;
  final bool isDefault;
}
