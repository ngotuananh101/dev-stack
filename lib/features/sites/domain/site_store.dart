import 'site_model.dart';

/// The typed SQL operations the Sites mutation workflow needs.
///
/// Plain Dart: the SQLite adapter implements it and keeps SQL, row mapping and
/// transaction boundaries. Registration is not coupled to a provider lifetime;
/// the store is supplied by whatever builds the workflow.
abstract interface class SiteStore {
  List<SiteModel> list();

  SiteModel? get(int id);

  List<SiteModel> listAutoStartCli();

  SiteModel insert(SiteModel site);

  List<SiteModel> insertAll(List<SiteModel> sites);

  void update(SiteModel site);

  void deleteAll(Iterable<int> ids);
}
