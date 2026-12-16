import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/supervisor_manager.dart';
import '../../domain/supervisor_program_store.dart';

final supervisorProgramStoreProvider = Provider<SupervisorProgramStore>((ref) {
  throw StateError('Bind Supervisor storage with supervisorOverrides.');
});

final supervisorManagerProvider = Provider<SupervisorManager>((ref) {
  throw StateError('Bind Supervisor runtime with supervisorOverrides.');
});
