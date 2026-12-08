import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import '../models/camera.dart';
import '../services/permissions.dart';
import '../services/hotspot.dart';
import '../services/discovery.dart';
import '../services/stream.dart';
import '../widgets/camera_card.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final DiscoveryService _discovery = DiscoveryService();
  final TextEditingController _manualIpController = TextEditingController();
  
  HotspotInfo? _hotspotInfo;
  bool _isScanning = false;
  bool _localHotspotActive = false;
  String _localHotspotSsid = '';
  String _localHotspotPassword = '';
  bool _permissionsGranted = false;
  List<String> _missingPermissions = [];
  
  final Map<String, DiscoveredCamera> _cameras = {};
  final Map<String, MjpegStreamClient> _streamClients = {};

  @override
  void initState() {
    super.initState();
    _initApp();
  }

  Future<void> _initApp() async {
    await _checkPermissions();
    await _checkLocalHotspotStatus();
    _listenForDiscoveredCameras();
    _periodicHotspotDetection();
  }

  Future<void> _checkPermissions() async {
    final granted = await PermissionService.arePermissionsGranted();
    final required = PermissionService.getRequiredPermissions();
    final statuses = <MapEntry<Permission, PermissionStatus>>[];
    for (final p in required) {
      statuses.add(MapEntry(p, await p.status));
    }
    
    if (mounted) {
      setState(() {
        _permissionsGranted = granted;
        if (!granted) {
          _missingPermissions = PermissionService.getMissingPermissions(statuses);
        }
      });
    }
  }

  Future<void> _checkLocalHotspotStatus() async {
    final active = await HotspotService.isLocalHotspotActive();
    if (mounted) {
      setState(() => _localHotspotActive = active);
    }
  }

  void _listenForDiscoveredCameras() {
    _discovery.discoveryStream.listen((camera) {
      if (mounted && !_cameras.containsKey(camera.id)) {
        setState(() {
          _cameras[camera.id] = camera;
        });
      }
    });
  }

  void _periodicHotspotDetection() {
    Future.doWhile(() async {
      await Future.delayed(const Duration(seconds: 5));
      if (mounted) {
        final info = await HotspotService.detectHotspotSubnet();
        setState(() => _hotspotInfo = info);
        return true;
      }
      return false;
    });
  }

  Future<void> _requestPermissions() async {
    final granted = await PermissionService.checkAndRequestPermissions();
    if (mounted) {
      setState(() => _permissionsGranted = granted);
    }
    if (granted) {
      _scanForCameras();
    } else {
      await _checkPermissions();
    }
  }

  Future<void> _scanForCameras() async {
    if (_isScanning) return;
    if (!_permissionsGranted) {
      await _requestPermissions();
      return;
    }

    if (mounted) {
      setState(() => _isScanning = true);
    }
    _cameras.clear();

    final subnet = _hotspotInfo?.subnet ?? '192.168.43.0/24';
    await _discovery.startDiscovery(subnet: subnet);

    // Auto-stop after 10 seconds
    await Future.delayed(const Duration(seconds: 10));
    if (mounted) {
      await _discovery.stopDiscovery();
      setState(() => _isScanning = false);
    }
  }

  Future<void> _toggleLocalHotspot() async {
    if (_localHotspotActive) {
      await HotspotService.stopLocalHotspot();
      if (mounted) {
        setState(() {
          _localHotspotActive = false;
          _localHotspotSsid = '';
          _localHotspotPassword = '';
        });
      }
    } else {
      final success = await HotspotService.startLocalHotspot();
      if (success && mounted) {
        setState(() {
          _localHotspotActive = true;
          _localHotspotSsid = 'ESP32CAM_AP';
          _localHotspotPassword = '12345678';
        });
      }
    }
  }

  Future<void> _addManualCamera() async {
    final url = _manualIpController.text.trim();
    if (url.isNotEmpty) {
      await _discovery.addManualCamera(url);
      _manualIpController.clear();
    }
  }

  void _removeCamera(String cameraId) {
    if (mounted) {
      setState(() {
        _cameras.remove(cameraId);
        _streamClients.remove(cameraId)?.dispose();
      });
    }
  }

  @override
  void dispose() {
    _discovery.stopDiscovery();
    for (final client in _streamClients.values) {
      client.dispose();
    }
    _manualIpController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('DualEspCam'),
        backgroundColor: theme.colorScheme.surfaceContainerHighest,
        elevation: 0,
      ),
      body: SafeArea(
        child: Column(
          children: [
            // Permission Banner
            if (!_permissionsGranted) _buildPermissionBanner(),
            
            // Hotspot & Discovery Controls
            _buildHotspotControls(),
            
            // Manual IP Entry
            _buildManualEntry(),
            
            // Camera Feeds
            Expanded(child: _buildCameraGrid()),
          ],
        ),
      ),
    );
  }

  Widget _buildPermissionBanner() {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      color: theme.colorScheme.errorContainer,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Permissions Required',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.bold,
              color: theme.colorScheme.onErrorContainer,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: _missingPermissions.map((p) => Chip(
              label: Text(p, style: TextStyle(color: theme.colorScheme.onErrorContainer)),
              backgroundColor: theme.colorScheme.error,
            )).toList(),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: _requestPermissions,
                  icon: const Icon(Icons.security),
                  label: const Text('Grant Permissions'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: theme.colorScheme.error,
                    foregroundColor: theme.colorScheme.onError,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: PermissionService.openAppSettings,
                icon: const Icon(Icons.settings),
                label: const Text('App Settings'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildHotspotControls() {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.all(16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Hotspot & Discovery', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
            const SizedBox(height: 12),
            
            // System Hotspot Status
            Row(
              children: [
                Icon(
                  _hotspotInfo?.isActive == true ? Icons.wifi_tethering : Icons.wifi_off,
                  color: _hotspotInfo?.isActive == true ? Colors.green : Colors.red,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _hotspotInfo?.isActive == true ? 'System Hotspot: Active' : 'System Hotspot: Inactive',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w500,
                          color: _hotspotInfo?.isActive == true ? Colors.green : Colors.red,
                        ),
                      ),
                      if (_hotspotInfo != null) ...[
                        Text('Gateway: ${_hotspotInfo!.gatewayIp}', style: theme.textTheme.bodySmall),
                        Text('Subnet: ${_hotspotInfo!.subnet}', style: theme.textTheme.bodySmall),
                        Text('Phone IP: ${_hotspotInfo!.phoneIp}', style: theme.textTheme.bodySmall),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            
            const SizedBox(height: 12),
            const Divider(),
            const SizedBox(height: 12),
            
            // Local Hotspot Toggle
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Local-Only Hotspot', style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500)),
                      if (_localHotspotActive) ...[
                        Text('SSID: $_localHotspotSsid', style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w500)),
                        Text('Pass: $_localHotspotPassword', style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w500)),
                      ],
                    ],
                  ),
                ),
                Switch(
                  value: _localHotspotActive,
                  onChanged: (_) => _toggleLocalHotspot(),
                ),
              ],
            ),
            
            const SizedBox(height: 12),
            
            // Action Buttons
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: HotspotService.openSystemHotspotSettings,
                  icon: const Icon(Icons.settings),
                  label: const Text('Hotspot Settings'),
                ),
                FilledButton.icon(
                  onPressed: _isScanning ? null : _scanForCameras,
                  icon: _isScanning 
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.search),
                  label: Text(_isScanning ? 'Scanning...' : 'Scan for ESP32-CAMs'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildManualEntry() {
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Expanded(
              child: TextField(
                controller: _manualIpController,
                decoration: const InputDecoration(
                  labelText: 'Manual Camera URL',
                  hintText: 'http://192.168.43.10:81/stream',
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.link),
                ),
                onSubmitted: (_) => _addManualCamera(),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filled(
              onPressed: _addManualCamera,
              icon: const Icon(Icons.add),
              tooltip: 'Add Camera',
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCameraGrid() {
    if (_cameras.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              _isScanning ? Icons.search : Icons.videocam_off,
              size: 64,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 16),
            Text(
              _isScanning ? 'Scanning for ESP32-CAMs...' : 'No ESP32-CAMs found',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Connect ESP32-CAMs to hotspot and tap Scan',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final isLandscape = constraints.maxWidth > constraints.maxHeight;
        final crossAxisCount = isLandscape ? 2 : 1;
        
        return GridView.builder(
          padding: const EdgeInsets.all(16),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            childAspectRatio: 4 / 3,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
          ),
          itemCount: _cameras.length,
          itemBuilder: (context, index) {
            final camera = _cameras.values.elementAt(index);
            return CameraFeedCard(
              camera: camera,
              onReconnect: () {
                _streamClients[camera.id]?.reconnect();
              },
              onRemove: () => _removeCamera(camera.id),
              onStart: () {
                // Stream auto-starts in CameraFeedCard
              },
            );
          },
        );
      },
    );
  }
}