import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../services/mjpeg_stream.dart';

/// Renders an MJPEG camera feed (or frozen capture) with status & badges.
class CameraView extends StatelessWidget {
  final String title;
  final Uint8List? frame;
  final StreamConnectionStatus status;
  final String? ip;
  final bool frozen;
  final bool isLoading;
  final String? loadingLabel;
  final bool compact;
  final int quarterTurns;

  const CameraView({
    super.key,
    required this.title,
    required this.frame,
    required this.status,
    required this.ip,
    this.frozen = false,
    this.isLoading = false,
    this.loadingLabel,
    this.compact = false,
    this.quarterTurns = 0,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final statusColor = _statusColor();
    final statusText = _statusText();

    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: Container(
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: frozen
                ? colorScheme.primary
                : colorScheme.outlineVariant.withValues(alpha: 0.5),
            width: frozen ? 2 : 1,
          ),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (frame != null)
              RotatedBox(
                quarterTurns: quarterTurns,
                child: Image.memory(
                  frame!,
                  gaplessPlayback: true,
                  fit: BoxFit.cover,
                ),
              )
            else
              _buildPlaceholder(context, statusText),

            // Top badge row
            Positioned(
              top: compact ? 6 : 10,
              left: compact ? 6 : 10,
              right: compact ? 6 : 10,
              child: Row(
                children: [
                  Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: compact ? 6 : 10,
                      vertical: compact ? 3 : 5,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.65),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: statusColor,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          compact ? title : '$title • $statusText',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: compact ? 11 : 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  if (frozen)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: colorScheme.primary.withValues(alpha: 0.9),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        'FROZEN',
                        style: TextStyle(
                          color: colorScheme.onPrimary,
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 0.6,
                        ),
                      ),
                    ),
                ],
              ),
            ),

            if (isLoading)
              Container(
                color: Colors.black.withValues(alpha: 0.65),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const CircularProgressIndicator(),
                      if (loadingLabel != null) ...[
                        const SizedBox(height: 12),
                        Text(
                          loadingLabel!,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildPlaceholder(BuildContext context, String statusText) {
    final colorScheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              ip == null ? Icons.wifi_find : Icons.videocam_off_outlined,
              size: compact ? 24 : 40,
              color: colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 6),
            Text(
              ip == null ? 'Searching $title...' : statusText,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: compact ? 11 : 13,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Color _statusColor() {
    if (frozen) return Colors.lightBlueAccent;
    return switch (status) {
      StreamConnectionStatus.streaming => Colors.greenAccent,
      StreamConnectionStatus.connecting ||
      StreamConnectionStatus.reconnecting =>
        Colors.amberAccent,
      StreamConnectionStatus.error => Colors.redAccent,
      StreamConnectionStatus.stopped => Colors.grey,
    };
  }

  String _statusText() {
    if (frozen) return 'Frozen';
    return switch (status) {
      StreamConnectionStatus.streaming => ip ?? 'Live',
      StreamConnectionStatus.connecting => 'Connecting',
      StreamConnectionStatus.reconnecting => 'Reconnecting',
      StreamConnectionStatus.error => 'Error',
      StreamConnectionStatus.stopped => ip == null ? 'Not found' : 'Stopped',
    };
  }
}
