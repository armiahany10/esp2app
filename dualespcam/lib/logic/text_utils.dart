import '../models/ocr_document.dart';

/// Pure-Dart helpers for cleaning raw OCR text into 3–4 line paragraphs
/// (`P1`, `P2`, ...) wrapped in an [OcrDocument].
class TextUtils {
  TextUtils._();

  static final RegExp _arabicRegex = RegExp(r'[\u0600-\u06FF]');
  static final RegExp _hasWordCharRegex = RegExp(r'[A-Za-z0-9\u0600-\u06FF]');
  static final RegExp _whitespaceRegex = RegExp(r'[ \t]+');
  static final RegExp _endsWithSentencePunctRegex = RegExp(r'[.!?؟؛]$');
  static final RegExp _latinWordEndHyphenRegex = RegExp(r'[A-Za-z]-$');
  static final RegExp _latinWordStartRegex = RegExp(r'^[A-Za-z]');
  static final RegExp _sentenceBoundaryRegex =
      RegExp(r'(?:[!?؟؛]|\.(?=\s|$))');

  static const int _megaBlockThreshold = 320;
  static const int _targetChunkChars = 240;

  /// Converts raw OCR text into an [OcrDocument] containing `hasContent`,
  /// `paragraphCount`, and cleaned paragraphs of at most [maxLinesPerParagraph]
  /// lines each (3–4 lines).
  static OcrDocument buildDocument(
    String rawOcrText, {
    int maxLinesPerParagraph = 4,
  }) {
    if (rawOcrText.trim().isEmpty) {
      return const OcrDocument.empty();
    }

    final normalized =
        rawOcrText.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final rawLines = normalized.split('\n');

    final paragraphs = <String>[];
    final currentGroup = <String>[];

    void flushGroup() {
      if (currentGroup.isEmpty) return;
      final joined = _joinLineGroup(currentGroup);
      currentGroup.clear();
      if (joined.isEmpty || !_hasWordCharRegex.hasMatch(joined)) return;

      if (joined.length > _megaBlockThreshold) {
        paragraphs.addAll(_splitMegaBlock(joined));
      } else {
        paragraphs.add(joined);
      }
    }

    for (final rawLine in rawLines) {
      final line = rawLine.replaceAll(_whitespaceRegex, ' ').trim();
      if (line.isEmpty) {
        flushGroup();
        continue;
      }
      if (!_hasWordCharRegex.hasMatch(line)) {
        // Ignore OCR punctuation/artifact noise lines.
        continue;
      }

      currentGroup.add(line);

      final count = currentGroup.length;
      if (count >= maxLinesPerParagraph ||
          (count >= 3 && _endsWithSentencePunctRegex.hasMatch(line))) {
        flushGroup();
      }
    }

    flushGroup();
    return OcrDocument.fromParagraphs(paragraphs);
  }

  static String _joinLineGroup(List<String> lines) {
    final buffer = StringBuffer();
    for (int i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (buffer.isEmpty) {
        buffer.write(line);
        continue;
      }

      final current = buffer.toString();
      if (_latinWordEndHyphenRegex.hasMatch(current) &&
          _latinWordStartRegex.hasMatch(line)) {
        // Rejoin hyphenated word broken across two OCR lines.
        buffer
          ..clear()
          ..write(current.substring(0, current.length - 1))
          ..write(line);
      } else {
        buffer.write(' ');
        buffer.write(line);
      }
    }
    return buffer.toString().replaceAll(_whitespaceRegex, ' ').trim();
  }

  static List<String> _splitMegaBlock(String block) {
    final sentences = <String>[];
    int start = 0;
    for (final match in _sentenceBoundaryRegex.allMatches(block)) {
      final part = block.substring(start, match.end).trim();
      if (part.isNotEmpty && _hasWordCharRegex.hasMatch(part)) {
        sentences.add(part);
      }
      start = match.end;
    }
    if (start < block.length) {
      final tail = block.substring(start).trim();
      if (tail.isNotEmpty && _hasWordCharRegex.hasMatch(tail)) {
        sentences.add(tail);
      }
    }

    if (sentences.length <= 1) {
      return [block];
    }

    final chunks = <String>[];
    final current = StringBuffer();

    for (final sentence in sentences) {
      if (current.isEmpty) {
        current.write(sentence);
      } else if (current.length + 1 + sentence.length <= _targetChunkChars) {
        current.write(' ');
        current.write(sentence);
      } else {
        chunks.add(current.toString());
        current
          ..clear()
          ..write(sentence);
      }
    }

    if (current.isNotEmpty) {
      chunks.add(current.toString());
    }

    return chunks;
  }

  static bool containsArabic(String text) => _arabicRegex.hasMatch(text);
}
