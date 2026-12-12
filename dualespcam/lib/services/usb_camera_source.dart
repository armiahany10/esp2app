import 'dart:typed_data';
import 'package:flutter_ffi_uvc/flutter_ffi_uvc.dart';

/// Reads JPEG frames from a USB (UVC) webcam plugged into the phone via OTG.
class UsbCameraSource {
  bool _running = false;
  int? _textureId;

  bool get isRunning => _running;

  Future<bool> start() async {
    if (_running) return true;

    final devices = await uvcCamera.listUsbDevices();
    if (devices.isEmpty) return false;

    // Android asks the user for USB permission the first time.
    await uvcCamera.openUsbDevice(devices.first.deviceId);

    final textureId = await uvcCamera.createPreviewTexture();
    final result = await uvcCamera.startPreviewAuto(
      preference: UvcAutoPreviewPreference.quality,
    );
    if (!result.success) {
      await uvcCamera.disposePreviewTexture(textureId);
      await uvcCamera.closeUsbDevice();
      return false;
    }

    await uvcCamera.attachPreviewTexture(
      textureId,
      width: result.mode!.width,
      height: result.mode!.height,
    );

    _textureId = textureId;
    _running = true;
    return true;
  }

  /// Returns the latest frame as a JPEG, or null if none is available yet.
  Uint8List? grabJpeg() {
    if (!_running) return null;
    return uvcCamera.takePicture(quality: 90)?.jpegBytes;
  }

  Future<void> stop() async {
    if (!_running) return;
    _running = false;
    try {
      await uvcCamera.stopPreview();
      final id = _textureId;
      if (id != null) await uvcCamera.disposePreviewTexture(id);
      await uvcCamera.closeUsbDevice();
    } catch (_) {}
    _textureId = null;
  }
}
