import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../config.dart';
import '../models/app_settings.dart';

class DiscoveryResult {
  final String? eyeIp;
  final String? docIp;
  final String? hotspotSubnet;

  const DiscoveryResult({
    this.eyeIp,
    this.docIp,
    this.hotspotSubnet,
  });

  bool get hasBoth => eyeIp != null && docIp != null;
}

class _SubnetCandidate {
  final String prefix;
  final String selfIp;
  final int priority;

  const _SubnetCandidate({
    required this.prefix,
    required this.selfIp,
    required this.priority,
  });
}

/// Discovers the "eye" and "doc" ESP32-CAM boards on the phone's hotspot subnet.
class CameraDiscoveryService {
  static const int _batchSize = 25;

  Future<DiscoveryResult> discover({
    String manualEyeIp = '',
    String manualDocIp = '',
    String? lastEyeIp,
    String? lastDocIp,
  }) async {
    String? eyeIp = manualEyeIp.trim().isNotEmpty ? manualEyeIp.trim() : null;
    String? docIp = manualDocIp.trim().isNotEmpty ? manualDocIp.trim() : null;

    final candidates = await _detectSubnetCandidates();
    final hotspotSubnet =
        candidates.isNotEmpty ? '${candidates.first.prefix}.0/24' : null;

    if (eyeIp != null && docIp != null) {
      return DiscoveryResult(
        eyeIp: eyeIp,
        docIp: docIp,
        hotspotSubnet: hotspotSubnet,
      );
    }

    final client = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 500);

    try {
      // 1. Fast probe of last known IPs.
      final probes = <Future<void>>[];
      if (eyeIp == null && lastEyeIp != null && lastEyeIp.trim().isNotEmpty) {
        probes.add(_probeIp(client, lastEyeIp.trim()).then((role) {
          if (role == 'eye') eyeIp ??= lastEyeIp.trim();
          if (role == 'doc') docIp ??= lastEyeIp.trim();
        }));
      }
      if (docIp == null &&
          lastDocIp != null &&
          lastDocIp.trim().isNotEmpty &&
          lastDocIp.trim() != lastEyeIp?.trim()) {
        probes.add(_probeIp(client, lastDocIp.trim()).then((role) {
          if (role == 'eye') eyeIp ??= lastDocIp.trim();
          if (role == 'doc') docIp ??= lastDocIp.trim();
        }));
      }
      if (probes.isNotEmpty) {
        await Future.wait(probes);
      }

      if (eyeIp != null && docIp != null) {
        await AppSettingsData.saveLastKnownIps(eyeIp: eyeIp, docIp: docIp);
        return DiscoveryResult(
          eyeIp: eyeIp,
          docIp: docIp,
          hotspotSubnet: hotspotSubnet,
        );
      }

      // 2. Scan /24 subnets in batches of 25, stopping once both roles are found.
      for (final candidate in candidates) {
        if (eyeIp != null && docIp != null) break;

        final ipsToScan = <String>[];
        for (int host = 1; host <= 254; host++) {
          final ip = '${candidate.prefix}.$host';
          if (ip == candidate.selfIp) continue;
          if (ip == eyeIp || ip == docIp) continue;
          ipsToScan.add(ip);
        }

        for (int i = 0; i < ipsToScan.length; i += _batchSize) {
          if (eyeIp != null && docIp != null) break;

          final end = (i + _batchSize).clamp(0, ipsToScan.length);
          final batch = ipsToScan.sublist(i, end);

          await Future.wait(
            batch.map((ip) async {
              final role = await _probeIp(client, ip);
              if (role == 'eye') eyeIp ??= ip;
              if (role == 'doc') docIp ??= ip;
            }),
          );
        }
      }
    } finally {
      client.close(force: true);
    }

    if (eyeIp != null || docIp != null) {
      await AppSettingsData.saveLastKnownIps(eyeIp: eyeIp, docIp: docIp);
    }

    return DiscoveryResult(
      eyeIp: eyeIp,
      docIp: docIp,
      hotspotSubnet: hotspotSubnet,
    );
  }

  Future<String?> _probeIp(HttpClient client, String ip) async {
    try {
      final request = await client
          .getUrl(Uri.parse(AppConfig.idUrl(ip)))
          .timeout(const Duration(milliseconds: 600));
      final response =
          await request.close().timeout(const Duration(milliseconds: 700));
      if (response.statusCode != 200) {
        await response.drain<void>();
        return null;
      }

      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(milliseconds: 700));
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) {
        final role = decoded['role']?.toString().trim().toLowerCase();
        if (role == 'eye' || role == 'doc') {
          return role;
        }
      }
    } catch (_) {
      // Expected for non-ESP hosts.
    }
    return null;
  }

  Future<List<_SubnetCandidate>> _detectSubnetCandidates() async {
    final results = <_SubnetCandidate>[];
    final seenPrefixes = <String>{};

    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLinkLocal: false,
      );

      for (final iface in interfaces) {
        final name = iface.name.toLowerCase();
        if (_isExcludedInterface(name)) continue;

        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (ip.startsWith('127.') || !_isPrivateIpv4(ip)) continue;

          final parts = ip.split('.');
          if (parts.length != 4) continue;
          final prefix = '${parts[0]}.${parts[1]}.${parts[2]}';
          if (seenPrefixes.add(prefix)) {
            results.add(
              _SubnetCandidate(
                prefix: prefix,
                selfIp: ip,
                priority: _interfacePriority(name, prefix),
              ),
            );
          }
        }
      }
    } catch (e) {
      debugPrint('Failed to inspect network interfaces: $e');
    }

    results.sort((a, b) => a.priority.compareTo(b.priority));

    if (results.isEmpty) {
      results.add(
        const _SubnetCandidate(
          prefix: '192.168.43',
          selfIp: '192.168.43.1',
          priority: 99,
        ),
      );
    }

    return results;
  }

  static bool _isExcludedInterface(String name) {
    const excluded = [
      'rmnet',
      'ccmni',
      'pdp',
      'wwan',
      'tun',
      'dummy',
      'clat',
      'lo',
    ];
    return excluded.any(name.startsWith);
  }

  static bool _isPrivateIpv4(String ip) {
    if (ip.startsWith('192.168.') || ip.startsWith('10.')) return true;
    final parts = ip.split('.');
    if (parts.length != 4) return false;
    final first = int.tryParse(parts[0]) ?? -1;
    final second = int.tryParse(parts[1]) ?? -1;
    return first == 172 && second >= 16 && second <= 31;
  }

  static int _interfacePriority(String name, String prefix) {
    const hotspotNames = [
      'ap',
      'swlan',
      'softap',
      'wlan1',
      'wlan2',
      'tether',
      'rndis',
    ];
    if (hotspotNames.any(name.contains)) return 0;
    if (prefix.startsWith('192.168.43') || prefix.startsWith('192.168.137')) {
      return 1;
    }
    if (name.startsWith('wlan')) return 2;
    return 3;
  }
}
