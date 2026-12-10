int sqliteBool(bool value) => value ? 1 : 0;

int? sqliteTime(DateTime? value) => value?.microsecondsSinceEpoch;

DateTime? modelTime(Object? value) =>
    value == null ? null : DateTime.fromMicrosecondsSinceEpoch(value as int);
