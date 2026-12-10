class DatabaseRecord {
  int id = 0; // Zero denotes a new record.
  late String name;

  late String username;
  late String password;
  late String engineAppId; // e.g., 'mysql', 'mariadb', 'mongodb'
  String? note;

  late DateTime createdAt;

  DatabaseRecord();
}
