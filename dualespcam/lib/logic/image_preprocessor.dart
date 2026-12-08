import 'dart:math' as math;
import 'dart:typed_data';
import 'package:image/image.dart' as img;

/// Pure-Dart image enhancement helpers designed to run inside isolates.
///
/// Compensates for low-cost ESP32-CAM OV2640 softness, bright white paper /
/// screen glare, color casts, and low-light luminosity issues.
class ImagePreprocessor {
  ImagePreprocessor._();

  /// Enhances a captured document JPEG before OCR (anti-glare illumination
  /// normalization, contrast stretch, adaptive gamma, and mild sharpening).
  static Uint8List enhanceDocumentForOcr(Uint8List jpegBytes) {
    final decoded = img.decodeJpg(jpegBytes);
    if (decoded == null) return jpegBytes;

    final w = decoded.width;
    final h = decoded.height;
    final total = w * h;
    if (total == 0) return jpegBytes;

    final luma = Uint8List(total);
    final hist = Int32List(256);

    int idx = 0;
    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        final p = decoded.getPixel(x, y);
        final v = (0.299 * p.r + 0.587 * p.g + 0.114 * p.b)
            .round()
            .clamp(0, 255);
        luma[idx++] = v;
        hist[v]++;
      }
    }

    final median = _percentileFromHist(hist, total, 0.50);
    final work = Uint8List(total);

    if (median >= 95) {
      // Light background / paper / bright white screen:
      // 2D integral-image local illumination normalization to remove glare hotspots.
      final stride = w + 1;
      final integral = Int32List(stride * (h + 1));

      for (int y = 0; y < h; y++) {
        int rowSum = 0;
        final rowOffset = y * w;
        final curRow = (y + 1) * stride;
        final prevRow = y * stride;
        for (int x = 0; x < w; x++) {
          rowSum += luma[rowOffset + x];
          integral[curRow + x + 1] = integral[prevRow + x + 1] + rowSum;
        }
      }

      final radius = math.max(12, math.min(w, h) ~/ 18);
      final normHist = Int32List(256);

      for (int y = 0; y < h; y++) {
        final y0 = math.max(0, y - radius);
        final y1 = math.min(h - 1, y + radius);
        final top = y0 * stride;
        final bottom = (y1 + 1) * stride;
        final yHeight = y1 - y0 + 1;

        for (int x = 0; x < w; x++) {
          final x0 = math.max(0, x - radius);
          final x1 = math.min(w - 1, x + radius);
          final area = (x1 - x0 + 1) * yHeight;
          final sum = integral[bottom + x1 + 1] -
              integral[top + x1 + 1] -
              integral[bottom + x0] +
              integral[top + x0];
          final bg = sum / area;

          final pixIdx = y * w + x;
          final orig = luma[pixIdx];
          final divided = (orig * 225.0) / math.max(bg, 32.0);
          final blended = (0.75 * divided + 0.25 * orig).round().clamp(0, 255);
          work[pixIdx] = blended;
          normHist[blended]++;
        }
      }

      final pLow = _percentileFromHist(normHist, total, 0.02);
      final pHigh = _percentileFromHist(normHist, total, 0.98);
      final stretchLut = _buildStretchGammaLut(pLow, pHigh, 1.0, minSpan: 16);

      int sumAfter = 0;
      for (int i = 0; i < total; i++) {
        final v = stretchLut[work[i]];
        work[i] = v;
        sumAfter += v;
      }

      final meanAfter = sumAfter / total;
      if (meanAfter > 195.0) {
        final darkenLut = _buildGammaOnlyLut(1.25);
        for (int i = 0; i < total; i++) {
          work[i] = darkenLut[work[i]];
        }
      }
    } else {
      // Dark-mode screen or dim lighting: gentle lift + contrast stretch.
      final pLow = _percentileFromHist(hist, total, 0.01);
      final pHigh = _percentileFromHist(hist, total, 0.99);
      final lut = _buildStretchGammaLut(pLow, pHigh, 0.78, minSpan: 16);
      for (int i = 0; i < total; i++) {
        work[i] = lut[luma[i]];
      }
    }

    // Mild 4-neighbor unsharp mask to counter soft OV2640 focus.
    final outImg = img.Image(width: w, height: h);
    const strength = 0.45;

    for (int y = 0; y < h; y++) {
      final rowOffset = y * w;
      final isYEdge = y == 0 || y == h - 1;
      for (int x = 0; x < w; x++) {
        final pixIdx = rowOffset + x;
        final v = work[pixIdx];
        int sharp = v;
        if (!isYEdge && x > 0 && x < w - 1) {
          final avg4 = (work[pixIdx - 1] +
                  work[pixIdx + 1] +
                  work[pixIdx - w] +
                  work[pixIdx + w]) *
              0.25;
          sharp = (v + strength * (v - avg4)).round().clamp(0, 255);
        }
        outImg.setPixelRgb(x, y, sharp, sharp, sharp);
      }
    }

    return Uint8List.fromList(img.encodeJpg(outImg, quality: 90));
  }

  /// Mutates a resized eye-camera image in-place to correct white balance,
  /// screen-glare overexposure, dark rooms, and low contrast if needed for display.
  static void enhanceEyeImage(img.Image image) {
    final w = image.width;
    final h = image.height;
    final total = w * h;
    if (total == 0) return;

    double sumR = 0;
    double sumG = 0;
    double sumB = 0;
    double sumLuma = 0;
    final hist = Int32List(256);

    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        final p = image.getPixel(x, y);
        final r = p.r.toDouble();
        final g = p.g.toDouble();
        final b = p.b.toDouble();
        sumR += r;
        sumG += g;
        sumB += b;
        final lum = (0.299 * r + 0.587 * g + 0.114 * b).round().clamp(0, 255);
        hist[lum]++;
        sumLuma += lum;
      }
    }

    final meanR = sumR / total;
    final meanG = sumG / total;
    final meanB = sumB / total;
    final avgGray = (meanR + meanG + meanB) / 3.0;

    final gainR = (avgGray / math.max(meanR, 1.0)).clamp(0.80, 1.25);
    final gainG = (avgGray / math.max(meanG, 1.0)).clamp(0.80, 1.25);
    final gainB = (avgGray / math.max(meanB, 1.0)).clamp(0.80, 1.25);

    final pLow = _percentileFromHist(hist, total, 0.01);
    final pHigh = _percentileFromHist(hist, total, 0.99);
    final meanLuma = (sumLuma / total) / 255.0;

    double gamma = 1.0;
    if (meanLuma > 0.62) {
      gamma = (meanLuma / 0.52).clamp(1.0, 1.65);
    } else if (meanLuma < 0.34) {
      gamma = (meanLuma / 0.44).clamp(0.55, 1.0);
    }

    final lut = _buildStretchGammaLut(pLow, pHigh, gamma, minSpan: 20);

    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        final p = image.getPixel(x, y);
        final rIdx = (p.r * gainR).round().clamp(0, 255);
        final gIdx = (p.g * gainG).round().clamp(0, 255);
        final bIdx = (p.b * gainB).round().clamp(0, 255);
        p.r = lut[rIdx];
        p.g = lut[gIdx];
        p.b = lut[bIdx];
      }
    }
  }

  static int _percentileFromHist(Int32List hist, int total, double fraction) {
    final target = (total * fraction).round().clamp(1, total);
    int acc = 0;
    for (int i = 0; i < 256; i++) {
      acc += hist[i];
      if (acc >= target) return i;
    }
    return 255;
  }

  static Uint8List _buildStretchGammaLut(
    int pLow,
    int pHigh,
    double gamma, {
    required int minSpan,
  }) {
    final lut = Uint8List(256);
    final stretch = (pHigh - pLow) > minSpan;
    final span = (pHigh - pLow).toDouble();

    for (int i = 0; i < 256; i++) {
      double norm;
      if (stretch) {
        norm = ((i - pLow) / span).clamp(0.0, 1.0);
      } else {
        norm = i / 255.0;
      }
      if (gamma != 1.0) {
        norm = math.pow(norm, gamma).toDouble();
      }
      lut[i] = (norm * 255.0).round().clamp(0, 255);
    }
    return lut;
  }

  static Uint8List _buildGammaOnlyLut(double gamma) {
    final lut = Uint8List(256);
    for (int i = 0; i < 256; i++) {
      final v = (math.pow(i / 255.0, gamma) * 255.0).round().clamp(0, 255);
      lut[i] = v;
    }
    return lut;
  }
}
