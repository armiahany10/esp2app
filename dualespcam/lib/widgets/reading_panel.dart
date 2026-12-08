import 'package:flutter/material.dart';
import '../controller/reader_controller.dart';
import '../logic/text_utils.dart';
import '../models/app_settings.dart';
import '../models/ocr_document.dart';

/// Displays structured OCR paragraphs (`P1`, `P2`, ... — 3–4 lines each)
/// with the currently spoken paragraph highlighted, or idle guidance /
/// "No text" status when `!document.hasContent`.
class ReadingPanel extends StatelessWidget {
  final ReaderPhase phase;
  final OcrDocument document;
  final int currentParagraphIndex;
  final bool lastCaptureHadNoText;
  final ReadingLanguage language;

  const ReadingPanel({
    super.key,
    required this.phase,
    required this.document,
    required this.currentParagraphIndex,
    required this.lastCaptureHadNoText,
    required this.language,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final hasText = document.hasContent;
    final isRtl = language.isRtl || TextUtils.containsArabic(document.fullText);

    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: colorScheme.surfaceContainerHigh,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: colorScheme.outlineVariant.withValues(alpha: 0.4),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  phase == ReaderPhase.reading
                      ? Icons.record_voice_over
                      : Icons.article_outlined,
                  size: 18,
                  color: colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Text(
                  phase == ReaderPhase.reading
                      ? 'Reading Aloud'
                      : 'Document Text',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const Spacer(),
                if (hasText)
                  _badge(
                    context,
                    phase == ReaderPhase.reading
                        ? 'P${(currentParagraphIndex + 1).clamp(1, document.paragraphCount)} / ${document.paragraphCount}'
                        : '${document.paragraphCount} paragraphs',
                    colorScheme.primaryContainer,
                    colorScheme.onPrimaryContainer,
                  )
                else if (lastCaptureHadNoText)
                  _badge(
                    context,
                    'No text',
                    colorScheme.secondaryContainer,
                    colorScheme.onSecondaryContainer,
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Expanded(
              child: SingleChildScrollView(
                child: hasText
                    ? _buildParagraphList(context, isRtl)
                    : _buildIdleHelp(context),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _badge(
    BuildContext context,
    String text,
    Color bg,
    Color fg,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: fg,
              fontWeight: FontWeight.bold,
            ),
      ),
    );
  }

  Widget _buildParagraphList(BuildContext context, bool isRtl) {
    final colorScheme = Theme.of(context).colorScheme;
    final isReading = phase == ReaderPhase.reading;

    return Directionality(
      textDirection: isRtl ? TextDirection.rtl : TextDirection.ltr,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (int i = 0; i < document.paragraphCount; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            _buildParagraphCard(
              context,
              index: i,
              text: document.paragraphs[i],
              isCurrent: isReading && i == currentParagraphIndex,
              isSpoken: isReading && i < currentParagraphIndex,
              colorScheme: colorScheme,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildParagraphCard(
    BuildContext context, {
    required int index,
    required String text,
    required bool isCurrent,
    required bool isSpoken,
    required ColorScheme colorScheme,
  }) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: isCurrent
            ? colorScheme.primaryContainer.withValues(alpha: 0.55)
            : colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isCurrent
              ? colorScheme.primary
              : colorScheme.outlineVariant.withValues(alpha: 0.35),
          width: isCurrent ? 1.5 : 1,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: isCurrent
                  ? colorScheme.primary
                  : colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              'P${index + 1}',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.bold,
                color: isCurrent
                    ? colorScheme.onPrimary
                    : colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: SelectableText(
              text,
              style: TextStyle(
                fontSize: 15,
                height: 1.5,
                fontWeight: isCurrent ? FontWeight.w600 : FontWeight.w400,
                color: isCurrent
                    ? colorScheme.onPrimaryContainer
                    : isSpoken
                        ? colorScheme.onSurfaceVariant
                        : colorScheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildIdleHelp(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final muted = colorScheme.onSurfaceVariant;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (lastCaptureHadNoText) ...[
          Text(
            'No readable text detected in the last capture — adjust camera or lighting and hold eyes closed 3s to try again.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colorScheme.secondary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 10),
        ] else ...[
          Text(
            'Point the Doc camera at a page or screen, then:',
            style: theme.textTheme.bodyMedium?.copyWith(color: muted),
          ),
          const SizedBox(height: 8),
        ],
        Text(
          '• Close eyes 3s → START (capture, OCR & read aloud)\n'
          '• While reading, close 1–2s then open → SKIP to next paragraph (P1 → P2)\n'
          '• While reading, close 3s → STOP and return to live view',
          style: theme.textTheme.bodySmall?.copyWith(
            color: muted,
            height: 1.5,
          ),
        ),
      ],
    );
  }
}
