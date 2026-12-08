import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import '../config.dart';
import '../logic/text_utils.dart';
import '../models/app_settings.dart';
import '../models/ocr_document.dart';

class OcrException implements Exception {
  final String message;
  const OcrException(this.message);

  @override
  String toString() => message;
}

/// Sends a captured JPEG document frame to OCR.space and returns an
/// [OcrDocument] with `hasContent`, `paragraphCount`, and `P1..Pn` paragraphs.
class OcrService {
  Future<OcrDocument> recognizeDocument({
    required Uint8List jpegBytes,
    required String apiKey,
    required ReadingLanguage language,
  }) async {
    final trimmedKey = apiKey.trim();
    if (trimmedKey.isEmpty) {
      throw const OcrException('OCR API key is missing in Settings.');
    }

    final request = http.MultipartRequest(
      'POST',
      Uri.parse(AppConfig.ocrEndpoint),
    );
    request.headers['apikey'] = trimmedKey;
    request.fields['OCREngine'] = '2';
    request.fields['filetype'] = 'JPG';
    request.fields['language'] = language.ocrLanguage;
    request.fields['scale'] = 'true';
    request.fields['detectOrientation'] = 'true';
    request.fields['isOverlayRequired'] = 'false';

    request.files.add(
      http.MultipartFile.fromBytes(
        'file',
        jpegBytes,
        filename: 'document.jpg',
      ),
    );

    final http.StreamedResponse streamedResponse;
    final http.Response response;
    try {
      streamedResponse =
          await request.send().timeout(const Duration(seconds: 25));
      response = await http.Response.fromStream(streamedResponse)
          .timeout(const Duration(seconds: 25));
    } on SocketException {
      throw const OcrException(
        'No internet connection — enable mobile data for OCR.',
      );
    } on TimeoutException {
      throw const OcrException(
        'OCR timed out — check your internet connection and try again.',
      );
    }

    if (response.statusCode != 200) {
      throw OcrException('OCR server error (HTTP ${response.statusCode}).');
    }

    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw const OcrException('Unexpected OCR response format.');
    }

    final isErrored = decoded['IsErroredOnProcessing'] == true;
    if (isErrored) {
      final rawErr = decoded['ErrorMessage'];
      final message = rawErr is List
          ? rawErr.join(' ')
          : (rawErr?.toString() ?? 'OCR processing failed.');
      throw OcrException(message);
    }

    final results = decoded['ParsedResults'];
    if (results is! List || results.isEmpty) {
      return const OcrDocument.empty();
    }

    final buffer = StringBuffer();
    for (final item in results) {
      if (item is Map<String, dynamic>) {
        final text = item['ParsedText']?.toString() ?? '';
        if (text.trim().isNotEmpty) {
          if (buffer.isNotEmpty) buffer.writeln('\n');
          buffer.write(text);
        }
      }
    }

    final finalText = buffer.toString().trim();
    if (finalText.isEmpty) {
      return const OcrDocument.empty();
    }
    return TextUtils.buildDocument(finalText);
  }
}
