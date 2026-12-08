# AGENTS.md - DualEspCam Flutter

## Target Platform & Stack
- Platform: Android ONLY (no iOS)
- Framework: Flutter 3.x + Dart 3.x
- Language: Dart (100%)
- UI: Material 3 (Cupertino not needed)
- Min SDK: 26 (Android 8.0)
- Target SDK: 35

## Core Requirements
1. **Hotspot Management**: Open system hotspot settings, start/stop local-only hotspot
2. **Permission Handling**: Android 13+ NEARBY_WIFI_DEVICES, Android 12- ACCESS_FINE_LOCATION
3. **ESP32-CAM Discovery**: Scan hotspot subnet (port 81/80), mDNS, UDP broadcast (port 4210)
4. **MJPEG Streaming**: Parse JPEG frames via SOI/EOI markers (0xFFD8/0xFFD9), multi-camera concurrent
5. **Cleartext HTTP**: ESP32-CAM uses plain HTTP (no HTTPS)

## Key Dependencies (pubspec.yaml)
```yaml
dependencies:
  flutter:
    sdk: flutter
  permission_handler: ^11.3.0
  wifi_iot: ^0.3.19+2
  network_info_plus: ^4.0.0
  multicast_dns: ^0.4.2
  http: ^1.2.0
  collection: ^1.18.0
```

## Architecture
- `lib/main.dart` - App entry, theme, routing
- `lib/services/permissions.dart` - Runtime permission handling
- `lib/services/hotspot.dart` - Hotspot control (system + local-only)
- `lib/services/discovery.dart` - ESP32-CAM discovery (subnet scan + mDNS + UDP)
- `lib/services/stream.dart` - MJPEG stream parser per camera
- `lib/widgets/camera_card.dart` - Individual camera feed widget
- `lib/screens/home.dart` - Main screen with controls + camera grid

## Build & Test
```bash
flutter pub get
flutter build apk --debug
flutter build apk --release
```
APK location: `build/app/outputs/flutter-apk/app-debug.apk`