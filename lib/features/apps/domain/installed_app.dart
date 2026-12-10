class InstalledApp {
  int id = 0; // Zero denotes a new record.
  late String appId;

  late String appName;
  late String location;
  late String status; // 'running', 'stopped', 'installing', 'not_installed'

  String? version; // The version currently installed
  DateTime? installedAt;

  String? execFilePath;
  String? cliFilePath;
  bool addedToPath = false;

  bool autoStartService = false;
  String? groupName;

  bool isDefault = false;

  String? extraInfoJson;

  InstalledApp({
    required this.appId,
    required this.appName,
    required this.location,
    required this.status,
    this.version,
    this.installedAt,
    this.execFilePath,
    this.cliFilePath,
    this.addedToPath = false,
    this.autoStartService = false,
    this.groupName,
    this.isDefault = false,
    this.extraInfoJson,
  });
}
