import 'package:flutter/material.dart';
import '../controller/reader_controller.dart';
import '../services/mjpeg_stream.dart';
import '../widgets/camera_view.dart';
import '../widgets/eye_indicator.dart';
import '../widgets/reading_panel.dart';
import 'settings_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final ReaderController _controller = ReaderController();

  @override
  void initState() {
    super.initState();
    _controller.init();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => SettingsScreen(controller: _controller),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final theme = Theme.of(context);
        final colorScheme = theme.colorScheme;
        final isReading = _controller.phase == ReaderPhase.reading;
        final isProcessing = _controller.phase == ReaderPhase.processing;
        final isLive = _controller.phase == ReaderPhase.live;

        return Scaffold(
          appBar: AppBar(
            title: const Text('Eye Reader'),
            actions: [
              IconButton(
                onPressed: (_controller.isCalibrating ||
                        _controller.eyeFrame == null ||
                        isProcessing)
                    ? null
                    : _controller.calibrateEye,
                icon: const Icon(Icons.center_focus_strong),
                tooltip: 'Calibrate Eye (4s)',
              ),
              IconButton(
                onPressed: _controller.openHotspotSettings,
                icon: const Icon(Icons.wifi_tethering),
                tooltip: 'Hotspot Settings',
              ),
              IconButton(
                onPressed:
                    _controller.isDiscovering ? null : _controller.rescanCameras,
                icon: _controller.isDiscovering
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh),
                tooltip: 'Rescan Cameras',
              ),
              IconButton(
                onPressed: _openSettings,
                icon: const Icon(Icons.settings_outlined),
                tooltip: 'Settings',
              ),
            ],
          ),
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildStatusRow(context),
                  if (_controller.isCalibrating) ...[
                    const SizedBox(height: 8),
                    _buildCalibrationBanner(context),
                  ],
                  if (_controller.errorMessage != null) ...[
                    const SizedBox(height: 8),
                    _buildErrorBanner(context, _controller.errorMessage!),
                  ],
                  const SizedBox(height: 10),

                  // Camera section: large Doc view + PiP Eye view
                  Expanded(
                    flex: 5,
                    child: Stack(
                      children: [
                        CameraView(
                          title: 'Doc Cam',
                          frame: _controller.docFrame,
                          status: _controller.docStatus,
                          ip: _controller.docIp,
                          frozen: !isLive,
                          isLoading: isProcessing,
                          loadingLabel: _controller.statusBanner ?? 'Running OCR...',
                        ),
                        Positioned(
                          right: 10,
                          bottom: 10,
                          width: 158,
                          height: 132,
                          child: Column(
                            children: [
                              Expanded(
                                child: CameraView(
                                  title: 'Eye',
                                  frame: _controller.eyeFrame,
                                  status: _controller.eyeStatus,
                                  ip: _controller.eyeIp,
                                  compact: true,
                                  quarterTurns:
                                      (_controller.settings.eyeRotationDegrees ~/
                                              90) %
                                          4,
                                ),
                              ),
                              const SizedBox(height: 4),
                              EyeIndicator(
                                detection: _controller.lastEyeDetection,
                                modelStatus: _controller.eyeDetector.status,
                                holdProgress: _controller.holdProgress,
                                phase: _controller.phase,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 10),

                  // Paragraph / Reading Panel
                  Expanded(
                    flex: 4,
                    child: ReadingPanel(
                      phase: _controller.phase,
                      document: _controller.document,
                      currentParagraphIndex: _controller.currentParagraphIndex,
                      lastCaptureHadNoText: _controller.lastCaptureHadNoText,
                      language: _controller.settings.language,
                    ),
                  ),

                  const SizedBox(height: 10),

                  // Backup on-screen START / SKIP / STOP controls
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed:
                              isLive && !isProcessing ? _controller.startReading : null,
                          icon: const Icon(Icons.play_arrow),
                          label: const Text('START'),
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 14),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.tonalIcon(
                          onPressed:
                              isReading ? _controller.skipParagraph : null,
                          icon: const Icon(Icons.skip_next),
                          label: const Text('SKIP'),
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 14),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: (isReading || isProcessing)
                              ? _controller.stopReading
                              : null,
                          icon: const Icon(Icons.stop),
                          label: const Text('STOP'),
                          style: FilledButton.styleFrom(
                            backgroundColor: (isReading || isProcessing)
                                ? colorScheme.error
                                : colorScheme.surfaceContainerHighest,
                            foregroundColor: (isReading || isProcessing)
                                ? colorScheme.onError
                                : colorScheme.onSurfaceVariant,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildStatusRow(BuildContext context) {
    final eyeOnline = _controller.eyeStatus == StreamConnectionStatus.streaming;
    final docOnline = _controller.docStatus == StreamConnectionStatus.streaming ||
        _controller.phase != ReaderPhase.live;

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          _statusChip(
            context,
            label: _controller.eyeIp != null
                ? 'Eye ${_controller.eyeIp}'
                : 'Eye: searching',
            ok: eyeOnline,
            icon: Icons.visibility,
          ),
          const SizedBox(width: 8),
          _statusChip(
            context,
            label: _controller.docIp != null
                ? 'Doc ${_controller.docIp}'
                : 'Doc: searching',
            ok: docOnline && _controller.docIp != null,
            icon: Icons.document_scanner_outlined,
          ),
          const SizedBox(width: 8),
          _statusChip(
            context,
            label: _controller.isEyeCalibrated ? 'Eye Calibrated' : 'Eye Auto',
            ok: _controller.eyeDetector.isReady,
            icon: _controller.isEyeCalibrated
                ? Icons.verified_outlined
                : Icons.auto_awesome,
          ),
          const SizedBox(width: 8),
          _statusChip(
            context,
            label: _controller.settings.language.displayName,
            ok: true,
            icon: Icons.translate,
          ),
        ],
      ),
    );
  }

  Widget _statusChip(
    BuildContext context, {
    required String label,
    required bool ok,
    required IconData icon,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: ok
            ? colorScheme.primaryContainer.withValues(alpha: 0.45)
            : colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: ok
              ? colorScheme.primary.withValues(alpha: 0.6)
              : colorScheme.outlineVariant,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 14,
            color: ok ? colorScheme.primary : colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: ok ? colorScheme.onSurface : colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCalibrationBanner(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Material(
      color: colorScheme.primaryContainer,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.center_focus_strong,
                    size: 18, color: colorScheme.onPrimaryContainer),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _controller.calibrationPrompt ?? 'Calibrating eye...',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: colorScheme.onPrimaryContainer,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: _controller.calibrationProgress.clamp(0.0, 1.0),
                minHeight: 6,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorBanner(BuildContext context, String message) {
    final colorScheme = Theme.of(context).colorScheme;
    return Material(
      color: colorScheme.errorContainer,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Icon(Icons.error_outline, color: colorScheme.onErrorContainer),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: TextStyle(
                  fontSize: 12,
                  color: colorScheme.onErrorContainer,
                ),
              ),
            ),
            IconButton(
              onPressed: _controller.clearError,
              icon: Icon(Icons.close,
                  size: 18, color: colorScheme.onErrorContainer),
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
      ),
    );
  }
}
