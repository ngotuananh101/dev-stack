import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app_database.dart';

/// The root application scope supplies its already-initialized connection.
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  throw StateError('The application database must be bootstrapped first');
});
