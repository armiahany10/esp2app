/// Structured OCR result with content flag, paragraph count, and 3–4 line
/// paragraph blocks (`P1`, `P2`, ...).
class OcrDocument {
  final bool hasContent;
  final List<String> paragraphs;

  const OcrDocument({
    required this.hasContent,
    required this.paragraphs,
  });

  const OcrDocument.empty()
      : hasContent = false,
        paragraphs = const [];

  factory OcrDocument.fromParagraphs(List<String> items) {
    final cleaned = items
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (cleaned.isEmpty) {
      return const OcrDocument.empty();
    }
    return OcrDocument(
      hasContent: true,
      paragraphs: List<String>.unmodifiable(cleaned),
    );
  }

  int get paragraphCount => paragraphs.length;

  String get fullText => paragraphs.join('\n\n');

  Map<String, dynamic> toJson() => {
        'has_content': hasContent,
        'paragraph_count': paragraphCount,
        for (int i = 0; i < paragraphs.length; i++) 'P${i + 1}': paragraphs[i],
      };
}
