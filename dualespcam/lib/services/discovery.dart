import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:flutter/foundation.dart';
import '../models/camera.dart';

class DiscoveryService {
  RawDatagramSocket? _udpSocket;
  StreamSubscription? _udpSubscription;
  StreamController<DiscoveredCamera>? _discoveryController;
  bool _isScanning = false;

  Stream<DiscoveredCamera> get discoveryStream {
    _discoveryController ??= StreamController<DiscoveredCamera>.broadcast();
    return _discoveryController!.stream;
  }

  bool get isScanning => _isScanning;

  Future<void> startDiscovery({required String subnet}) async {
    if (_isScanning) return;
    _isScanning = true;
    _discoveryController ??= StreamController<DiscoveredCamera>.broadcast();

    // Start UDP listener first (non-blocking)
    _startUdpListener();
    
    // Then run subnet scan
    await _subnetScan(subnet);
  }

  Future<void> stopDiscovery() async {
    _isScanning = false;
    _udpSocket?.close();
    _udpSubscription?.cancel();
    _udpSocket = null;
    _udpSubscription = null;
  }

  Future<void> _subnetScan(String subnet) async {
    // Parse subnet like "192.168.43.0/24"
    final parts = subnet.split('.');
    if (parts.length < 3) return;
    
    final base = '${parts[0]}.${parts[1]}.${parts[2]}.';
    
    // Scan IPs 2-254 in parallel with semaphore
    const maxConcurrent = 40;
    final semaphore = Semaphore(maxConcurrent);
    final futures = <Future>[];

    for (int i = 2; i <= 254; i++) {
      final targetIp = '$base$i';
      if (!_isScanning) break;
      
      futures.add(_scanIp(targetIp, semaphore));
    }
    
    await Future.wait(futures);
  }

  Future<void> _scanIp(String ip, Semaphore semaphore) async {
    await semaphore.acquire();
    try {
      if (!_isScanning) return;
      
      // Try port 81 first (standard ESP32-CAM stream port)
      if (await _checkPortAndStream(ip, 81)) return;
      // Try port 80 (alternative)
      if (await _checkPortAndStream(ip, 80)) return;
    } finally {
      semaphore.release();
    }
  }

  Future<bool> _checkPortAndStream(String ip, int port) async {
    // Quick TCP connect test
    if (!await _testTcpConnect(ip, port)) return false;
    
    // HTTP stream verification
    if (await _verifyStreamEndpoint(ip, port)) {
      _emitCamera(DiscoveredCamera(
        id: 'scan_${ip}_$port',
        name: 'ESP32-CAM $ip',
        ip: ip,
        port: port,
        path: '/stream',
        method: DiscoveryMethod.subnetScan,
      ));
      return true;
    }
    return false;
  }

  Future<bool> _testTcpConnect(String ip, int port) async {
    try {
      final socket = await Socket.connect(ip, port, timeout: const Duration(milliseconds: 350));
      socket.destroy();
      return true;
    } catch (e) {
      return false;
    }
  }

  Future<bool> _verifyStreamEndpoint(String ip, int port) async {
    try {
      final url = Uri.http('$ip:$port', '/stream');
      final response = await http.get(url).timeout(const Duration(seconds: 1));
      final contentType = response.headers['content-type']?.toLowerCase() ?? '';
      return contentType.contains('multipart/x-mixed-replace') || 
             contentType.contains('image/jpeg');
    } catch (e) {
      return false;
    }
  }

  Future<void> _startUdpListener() async {
    try {
      _udpSocket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 4210);
      _udpSubscription = _udpSocket!.listen((event) {
        if (event == RawSocketEvent.read) {
          final datagram = _udpSocket!.receive();
          if (datagram != null) {
            _parseUdpBeacon(datagram.data, datagram.address.address);
          }
        }
      });
    } catch (e) {
      debugPrint('UDP listener error: $e');
    }
  }

  void _parseUdpBeacon(Uint8List data, String senderIp) {
    if (!_isScanning) return;
    
    try {
      // Format: ESP32CAM|<name>|<stream_port>|<stream_path>
      final message = utf8.decode(data).trim();
      final parts = message.split('|');
      
      if (parts.length >= 2 && parts[0] == 'ESP32CAM') {
        final name = parts[1];
        final port = parts.length > 2 ? int.tryParse(parts[2]) ?? 81 : 81;
        final path = parts.length > 3 ? parts[3] : '/stream';
        
        _emitCamera(DiscoveredCamera(
          id: 'udp_${senderIp}_$port',
          name: name,
          ip: senderIp,
          port: port,
          path: path,
          method: DiscoveryMethod.udpBroadcast,
        ));
      }
    } catch (e) {
      debugPrint('UDP beacon parse error: $e');
    }
  }

  void _emitCamera(DiscoveredCamera camera) {
    if (!_isScanning) return;
    _discoveryController?.add(camera);
  }

  Future<void> addManualCamera(String url) async {
    try {
      final uri = Uri.parse(url);
      final camera = DiscoveredCamera(
        id: 'manual_${uri.host}_${uri.port}',
        name: 'Manual: ${uri.host}',
        ip: uri.host,
        port: uri.port > 0 ? uri.port : 81,
        path: uri.path.isNotEmpty ? uri.path : '/stream',
        method: DiscoveryMethod.manual,
      );
      _emitCamera(camera);
    } catch (e) {
      debugPrint('Invalid manual URL: $e');
    }
  }
}

// Simple semaphore for limiting concurrent operations
class Semaphore {
  final int _maxPermits;
  int _availablePermits;
  final List<Completer<void>> _waiters = [];

  Semaphore(this._maxPermits) : _availablePermits = _maxPermits;

  Future<void> acquire() async {
    if (_availablePermits > 0) {
      _availablePermits--;
      return;
    }
    
    final completer = Completer<void>();
    _waiters.add(completer);
    return completer.future;
  }

  void release() {
    if (_waiters.isNotEmpty) {
      final completer = _waiters.removeAt(0);
      completer.complete();
    } else {
      _availablePermits = (_availablePermits + 1).clamp(0, _maxPermits);
    }
  }
}