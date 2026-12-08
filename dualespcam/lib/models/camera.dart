import 'dart:typed_data';

enum DiscoveryMethod { subnetScan, mdns, udpBroadcast, manual }

class DiscoveredCamera {
  final String id;
  final String name;
  final String ip;
  final int port;
  final String path;
  final DiscoveryMethod method;

  DiscoveredCamera({
    required this.id,
    required this.name,
    required this.ip,
    required this.port,
    required this.path,
    required this.method,
  });

  String get streamUrl => 'http://$ip:$port$path';

  factory DiscoveredCamera.fromJson(Map<String, dynamic> json) => DiscoveredCamera(
    id: json['id'] as String,
    name: json['name'] as String,
    ip: json['ip'] as String,
    port: json['port'] as int,
    path: json['path'] as String,
    method: DiscoveryMethod.values.byName(json['method'] as String),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'ip': ip,
    'port': port,
    'path': path,
    'method': method.name,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DiscoveredCamera && runtimeType == other.runtimeType && id == other.id;

  @override
  int get hashCode => id.hashCode;
}

enum StreamStatus { connecting, streaming, reconnecting, error, stopped }

class StreamState {
  final String cameraId;
  final StreamStatus status;
  final Uint8List? frameBytes;
  final int fps;
  final String? error;

  StreamState({
    required this.cameraId,
    this.status = StreamStatus.connecting,
    this.frameBytes,
    this.fps = 0,
    this.error,
  });

  StreamState copyWith({
    StreamStatus? status,
    Uint8List? frameBytes,
    int? fps,
    String? error,
  }) => StreamState(
    cameraId: cameraId,
    status: status ?? this.status,
    frameBytes: frameBytes ?? this.frameBytes,
    fps: fps ?? this.fps,
    error: error ?? this.error,
  );
}