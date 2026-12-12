import 'package:flutter/material.dart';
import '../controller/reader_controller.dart';
import '../services/eye_detector.dart';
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

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  final ReaderController _controller = ReaderController();
  bool _hideModelBanner = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller.init();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _controller.onAppResumed();
      case AppLifecycleState.inactive:
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        _controller.onAppPaused();
    }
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
                onPressed: _controller.toggleUsbDoc,
                icon: Icon(
                  _controller.useUsbDoc ? Icons.usb : Icons.usb_off,
                ),
                tooltip: _controller.useUsbDoc
                    ? 'Doc camera: USB (tap for Wi-Fi)'
                    : 'Doc camera: Wi-Fi (tap for USB)',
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
                  if ((_controller.eyeDetector.status ==
                              EyeModelStatus.missing ||
                          _controller.eyeDetector.status ==
                              EyeModelStatus.error) &&
                      !_hideModelBanner) ...[
                    const SizedBox(height: 8),
                    _buildModelBanner(context),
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
                          ip: _controller.useUsbDoc ? 'USB' : _controller.docIp,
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
                                child: GestureDetector(
                                  onTap: _controller.cycleEyeRotation,
                                  child: Tooltip(
                                    message: 'Tap to rotate eye view 90°',
                                    child: CameraView(
                                      title:
                                          'Eye ${_controller.settings.eyeRotationDegrees}°',
                                      frame: _controller.eyeFrame,
                                      status: _controller.eyeStatus,
                                      ip: _controller.eyeIp,
                                      compact: true,
                                      quarterTurns: (_controller
                                                  .settings.eyeRotationDegrees ~/
                                              90) %
                                          4,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 4),
                              EyeIndicator(
                                detection: _controller.lastEyeDetection,
                                modelStatus: _controller.eyeDetector.status,
                                holdProgress: _controller.holdProgress,
                                closedDuration: _controller.closedDuration,
                                waitingForReopen: _controller.waitingForReopen,
                                isArmed: _controller.isGestureArmed,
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
                      onParagraphTap: _controller.jumpToParagraph,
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
            label: _controller.useUsbDoc
                ? 'Doc USB'
                : (_controller.docIp != null
                    ? 'Doc ${_controller.docIp}'
                    : 'Doc: searching'),
            ok: _controller.useUsbDoc
                ? _controller.docStatus == StreamConnectionStatus.streaming
                : (docOnline && _controller.docIp != null),
            icon: Icons.document_scanner_outlined,
          ),
          const SizedBox(width: 8),
          _statusChip(
            context,
            label: _controller.eyeDetector.isReady ? 'OCEC Ready' : 'Model Offline',
            ok: _controller.eyeDetector.isReady,
            icon: Icons.memory,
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

  Widget _buildModelBanner(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final msg = _controller.eyeDetector.errorMessage ?? 'Eye model offline';
    return Material(
      color: colorScheme.tertiaryContainer,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Icon(Icons.info_outline, color: colorScheme.onTertiaryContainer),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '$msg On-screen START/SKIP/STOP buttons still work.',
                style: TextStyle(
                  fontSize: 12,
                  color: colorScheme.onTertiaryContainer,
                ),
              ),
            ),
            IconButton(
              onPressed: () => setState(() => _hideModelBanner = true),
              icon: Icon(Icons.close,
                  size: 18, color: colorScheme.onTertiaryContainer),
              visualDensity: VisualDensity.compact,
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
