import 'package:permission_handler/permission_handler.dart';

class PermissionService {
  static Future<bool> checkAndRequestPermissions() async {
    final List<Permission> requiredPermissions = getRequiredPermissions();
    
    final statuses = await requiredPermissions.request();
    
    return statuses.values.every((status) => status.isGranted);
  }

  static Future<bool> arePermissionsGranted() async {
    final List<Permission> requiredPermissions = getRequiredPermissions();
    for (final permission in requiredPermissions) {
      if (!await permission.isGranted) return false;
    }
    return true;
  }

  static Future<void> openAppSettings() async {
    await openAppSettings();
  }

  static Future<void> openLocationSettings() async {
    await Permission.location.request();
  }

  static List<Permission> getRequiredPermissions() {
    return [
      Permission.location,
      Permission.nearbyWifiDevices,
    ];
  }

  static List<String> getMissingPermissions(List<MapEntry<Permission, PermissionStatus>> statuses) {
    return statuses
        .where((e) => !e.value.isGranted)
        .map((e) => _permissionLabel(e.key))
        .toList();
  }

  static String _permissionLabel(Permission p) {
    switch (p) {
      case Permission.location:
        return 'Location (Android 12 and below)';
      case Permission.nearbyWifiDevices:
        return 'Nearby Wi-Fi Devices (Android 13+)';
      default:
        return p.toString();
    }
  }
}