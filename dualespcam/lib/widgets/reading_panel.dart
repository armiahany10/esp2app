import 'package:flutter/material.dart';
import '../controller/reader_controller.dart';
import '../logic/text_utils.dart';
import '../models/app_settings.dart';
import '../models/ocr_document.dart';

/// Displays structured OCR paragraphs (`P1`, `P2`, ... — 3–4 lines each)
/// with the currently spoken paragraph highlighted, smooth auto-scroll, and
/// tap-to-jump while reading.
class ReadingPanel extends StatefulWidget {
  final ReaderPhase phase;
  final OcrDocument document;
  final int currentParagraphIndex;
  final bool lastCaptureHadNoText;
  final ReadingLanguage language;
  final ValueChanged<int>? onParagraphTap;

  const ReadingPanel({
    super.key,
    required this.phase,
    required this.document,
    required this.currentParagraphIndex,
    required this.lastCaptureHadNoText,
    required this.language,
    this.onParagraphTap,
  });

  @override
  State<ReadingPanel> createState() => _ReadingPanelState();
}

class _ReadingPanelState extends State<ReadingPanel> {
  final List<GlobalKey> _paragraphKeys = <GlobalKey>[];

  @override
  void initState() {
    super.initState();
    _syncKeys();
    if (widget.phase == ReaderPhase.reading && widget.document.hasContent) {
      _scheduleScrollToActive();
    }
  }

  @override
  void didUpdateWidget(covariant ReadingPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.document.paragraphCount != widget.document.paragraphCount ||
        oldWidget.document != widget.document) {
      _syncKeys();
    }

    final shouldScroll = widget.phase == ReaderPhase.reading &&
        widget.document.hasContent &&
        (oldWidget.currentParagraphIndex != widget.currentParagraphIndex ||
            oldWidget.phase != widget.phase ||
            oldWidget.document != widget.document);
    if (shouldScroll) {
      _scheduleScrollToActive();
    }
  }

  void _syncKeys() {
    final count = widget.document.paragraphCount;
    while (_paragraphKeys.length < count) {
      _paragraphKeys.add(GlobalKey());
    }
    if (_paragraphKeys.length > count) {
      _paragraphKeys.removeRange(count, _paragraphKeys.length);
    }
  }

  void _scheduleScrollToActive() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final idx = widget.currentParagraphIndex;
      if (idx < 0 || idx >= _paragraphKeys.length) return;
      final ctx = _paragraphKeys[idx].currentContext;
      if (ctx == null) return;
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.25,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final hasText = widget.document.hasContent;
    final isRtl =
        widget.language.isRtl || TextUtils.containsArabic(widget.document.fullText);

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
                  widget.phase == ReaderPhase.reading
                      ? Icons.record_voice_over
                      : Icons.article_outlined,
                  size: 18,
                  color: colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Text(
                  widget.phase == ReaderPhase.reading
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
                    widget.phase == ReaderPhase.reading
                        ? 'P${(widget.currentParagraphIndex + 1).clamp(1, widget.document.paragraphCount)} / ${widget.document.paragraphCount}'
                        : '${widget.document.paragraphCount} paragraphs',
                    colorScheme.primaryContainer,
                    colorScheme.onPrimaryContainer,
                  )
                else if (widget.lastCaptureHadNoText)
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
    final isReading = widget.phase == ReaderPhase.reading;

    return Directionality(
      textDirection: isRtl ? TextDirection.rtl : TextDirection.ltr,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (int i = 0; i < widget.document.paragraphCount; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            _buildParagraphCard(
              context,
              key: _paragraphKeys[i],
              index: i,
              text: widget.document.paragraphs[i],
              isCurrent: isReading && i == widget.currentParagraphIndex,
              isSpoken: isReading && i < widget.currentParagraphIndex,
              colorScheme: colorScheme,
              onTap: isReading && widget.onParagraphTap != null
                  ? () => widget.onParagraphTap!(i)
                  : null,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildParagraphCard(
    BuildContext context, {
    required Key key,
    required int index,
    required String text,
    required bool isCurrent,
    required bool isSpoken,
    required ColorScheme colorScheme,
    VoidCallback? onTap,
  }) {
    return GestureDetector(
      key: key,
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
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
                onTap: onTap,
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
        if (widget.lastCaptureHadNoText) ...[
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
          '• While reading, close ~1–2.5s then open → SKIP to next paragraph (P1 → P2)\n'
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
