class TunnelModel {
  int id = 0; // Zero denotes a new record.

  late String name;
  late String provider; // 'cloudflare' | 'ngrok'

  late String targetType; // 'site' | 'port'

  String? targetSiteDomain;
  int targetPort = 80;

  String? authToken;
  String? customDomain;

  bool autoStart = false;
  bool forceHttp2;

  DateTime? createdAt;
  DateTime? lastActiveAt;

  TunnelModel({
    this.id = 0,
    required this.name,
    this.provider = 'cloudflare',
    this.targetType = 'site',
    this.targetSiteDomain,
    this.targetPort = 80,
    this.authToken,
    this.customDomain,
    this.autoStart = false,
    this.forceHttp2 = false,
    this.createdAt,
    this.lastActiveAt,
  });
}
