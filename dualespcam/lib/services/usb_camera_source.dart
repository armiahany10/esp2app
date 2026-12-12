import 'dart:typed_data';
import 'package:flutter_ffi_uvc/flutter_ffi_uvc.dart';

class UsbCameraSource {
  bool _running = false;
  bool get isRunning => _running;

  Future<bool> start() async {
    if (_running) return true;
    final devices = await uvcCamera.listUsbDevices();
    if (devices.isEmpty) return false;

    // بيطلب إذن USB من المستخدم أول مرة
    await uvcCamera.openUsbDevice(devices.first.deviceId);

    final result = await uvcCamera.startPreviewAuto(
      preference: UvcAutoPreviewPreference.quality,
    );
    _running = result.success;
    return _running;
  }

  /// بترجّع صورة JPEG، نفس نوع الصورة اللي بتجيلك من الـ ESP32
  Uint8List? grabJpeg() {
    if (!_running) return null;
    return uvcCamera.takePicture(quality: 90)?.jpegBytes;
  }

  Future<void> stop() async {
    if (!_running) return;
    await uvcCamera.stopPreview();
    await uvcCamera.closeUsbDevice();
    _running = false;
  }
}
