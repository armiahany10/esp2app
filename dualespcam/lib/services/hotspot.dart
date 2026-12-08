import 'dart:io';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:flutter/foundation.dart';

class HotspotService {
  static final NetworkInfo _networkInfo = NetworkInfo();

  // System hotspot - opens settings
  static Future<void> openSystemHotspotSettings() async {
    if (Platform.isAndroid) {
      try {
        // Open WiFi settings which includes hotspot settings
        await Process.run('am', ['start', '-a', 'android.settings.WIFI_SETTINGS']);
      } catch (e) {
        debugPrint('Failed to open WiFi settings: $e');
      }
    }
  }

  // Local-only hotspot - not available in current wifi_iot package
  // This is a placeholder for future implementation
  static Future<bool> startLocalHotspot({
    String? ssid,
    String? password,
  }) async {
    debugPrint('Local hotspot start requested but not implemented in current package');
    return false;
  }

  static Future<void> stopLocalHotspot() async {
    debugPrint('Local hotspot stop requested but not implemented in current package');
  }

  static Future<bool> isLocalHotspotActive() async {
    return false;
  }

  // Detect active hotspot subnet
  static Future<HotspotInfo?> detectHotspotSubnet() async {
    if (!Platform.isAndroid) return null;
    
    try {
      final wifiIP = await _networkInfo.getWifiIP();
      final wifiGateway = await _networkInfo.getWifiGatewayIP();
      final wifiName = await _networkInfo.getWifiName();
      final wifiBSSID = await _networkInfo.getWifiBSSID();
      
      if (wifiIP != null && wifiGateway != null) {
        // Check if this looks like a hotspot
        final isHotspot = _isLikelyHotspot(wifiIP, wifiGateway, wifiName);
        
        if (isHotspot) {
          final subnet = _calculateSubnet(wifiGateway);
          return HotspotInfo(
            gatewayIp: wifiGateway,
            phoneIp: wifiIP,
            subnet: subnet,
            ssid: wifiName ?? '',
            bssid: wifiBSSID ?? '',
            isActive: true,
          );
        }
      }
    } catch (e) {
      debugPrint('Error detecting hotspot: $e');
    }
    return null;
  }

  static bool _isLikelyHotspot(String phoneIp, String gateway, String? ssid) {
    // Common Android hotspot subnets
    final hotspotSubnets = [
      '192.168.43.',
      '192.168.',
      '10.',
    ];
    
    // Check if phone IP is in a hotspot subnet
    return hotspotSubnets.any((subnet) => phoneIp.startsWith(subnet));
  }

  static String _calculateSubnet(String gateway) {
    final parts = gateway.split('.');
    if (parts.length == 4) {
      return '${parts[0]}.${parts[1]}.${parts[2]}.0/24';
    }
    return '192.168.43.0/24';
  }
}

class HotspotInfo {
  final String gatewayIp;
  final String phoneIp;
  final String subnet;
  final String ssid;
  final String bssid;
  final bool isActive;

  HotspotInfo({
    required this.gatewayIp,
    required this.phoneIp,
    required this.subnet,
    required this.ssid,
    required this.bssid,
    required this.isActive,
  });
}