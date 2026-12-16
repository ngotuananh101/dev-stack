import 'tunnel_model.dart';

/// Persistence operations used by the tunnel runtime and desktop startup.
///
/// The SQLite feature keeps richer synchronous reads and reactive watch
/// semantics; this port exposes only what tunnel application code owns.
abstract interface class TunnelStore {
  Stream<List<TunnelModel>> watch();

  List<TunnelModel> listAutoStart();

  TunnelModel save(TunnelModel tunnel);

  void delete(int id);
}
