import 'dart:async';
import 'package:flutter/material.dart';
import '../models/camera.dart';
import '../services/stream.dart';

class CameraFeedCard extends StatefulWidget {
  final DiscoveredCamera camera;
  final VoidCallback onReconnect;
  final VoidCallback onRemove;
  final VoidCallback onStart;

  const CameraFeedCard({
    super.key,
    required this.camera,
    required this.onReconnect,
    required this.onRemove,
    required this.onStart,
  });

  @override
  State<CameraFeedCard> createState() => _CameraFeedCardState();
}

class _CameraFeedCardState extends State<CameraFeedCard> {
  MjpegStreamClient? _client;
  StreamState _state = StreamState(cameraId: '', status: StreamStatus.stopped);
  StreamSubscription? _subscription;

  @override
  void initState() {
    super.initState();
    _startStream();
  }

  @override
  void didUpdateWidget(covariant CameraFeedCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.camera.id != widget.camera.id) {
      _stopStream();
      _startStream();
    }
  }

  void _startStream() {
    _client = MjpegStreamClient(
      cameraId: widget.camera.id,
      streamUrl: widget.camera.streamUrl,
    );
    _subscription = _client!.stateStream.listen((state) {
      if (mounted) {
        setState(() => _state = state);
      }
    });
    _client!.start();
  }

  void _stopStream() {
    _subscription?.cancel();
    _client?.dispose();
    _client = null;
  }

  void _reconnect() {
    _client?.reconnect();
  }

  @override
  void dispose() {
    _stopStream();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isStreaming = _state.status == StreamStatus.streaming;

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          // Header
          Container(
            padding: const EdgeInsets.all(8),
            color: theme.colorScheme.surfaceContainerHighest,
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.camera.name,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        '${widget.camera.ip}:${widget.camera.port}${widget.camera.path}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                _StatusBadge(status: _state.status),
                if (isStreaming)
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Text(
                      'FPS: ${_state.fps}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
          ),

          // Video Feed
          AspectRatio(
            aspectRatio: 4 / 3,
            child: Container(
              color: Colors.black,
              child: _buildVideoContent(),
            ),
          ),

          // Controls
          Container(
            padding: const EdgeInsets.all(8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (_state.status != StreamStatus.stopped && _state.status != StreamStatus.connecting)
                  TextButton.icon(
                    onPressed: _reconnect,
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('Reconnect'),
                  ),
                const SizedBox(width: 8),
                TextButton.icon(
                  onPressed: widget.onRemove,
                  icon: const Icon(Icons.delete_outline, size: 18),
                  label: const Text('Remove'),
                  style: TextButton.styleFrom(
                    foregroundColor: theme.colorScheme.error,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildVideoContent() {
    switch (_state.status) {
      case StreamStatus.streaming:
        if (_state.frameBytes != null) {
          return Image.memory(
            _state.frameBytes!,
            fit: BoxFit.contain,
            gaplessPlayback: true,
            errorBuilder: (context, error, stackTrace) => _buildPlaceholder('Decoding error'),
          );
        }
        return _buildPlaceholder('Waiting for frames...');

      case StreamStatus.connecting:
        return _buildPlaceholder('Connecting...');

      case StreamStatus.reconnecting:
        return _buildPlaceholder('Reconnecting...\n${_state.error ?? ''}');

      case StreamStatus.error:
        return _buildErrorOverlay();

      case StreamStatus.stopped:
        return _buildStoppedOverlay();
    }
  }

  Widget _buildPlaceholder(String text) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const CircularProgressIndicator(strokeWidth: 2),
          const SizedBox(height: 12),
          Text(text, style: const TextStyle(color: Colors.white70)),
        ],
      ),
    );
  }

  Widget _buildErrorOverlay() {
    return Center(
      child: Container(
        padding: const EdgeInsets.all(16),
        margin: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.black87,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline, color: Colors.red, size: 32),
            const SizedBox(height: 8),
            Text(
              'Stream Error',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(color: Colors.red),
            ),
            const SizedBox(height: 4),
            Text(
              _state.error ?? 'Unknown error',
              style: const TextStyle(color: Colors.white70),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            ElevatedButton.icon(
              onPressed: _reconnect,
              icon: const Icon(Icons.refresh),
              label: const Text('Retry'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStoppedOverlay() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.videocam_off, color: Colors.white54, size: 48),
          const SizedBox(height: 12),
          const Text('Stream stopped', style: TextStyle(color: Colors.white54)),
          const SizedBox(height: 12),
          ElevatedButton.icon(
            onPressed: widget.onStart,
            icon: const Icon(Icons.play_arrow),
            label: const Text('Start Stream'),
          ),
        ],
      ),
    );
  }
}

class _StatusBadge extends StatelessWidget {
  final StreamStatus status;

  const _StatusBadge({required this.status});

  @override
  Widget build(BuildContext context) {
    final (label, color) = switch (status) {
      StreamStatus.streaming => ('LIVE', Colors.green),
      StreamStatus.connecting => ('CONNECTING', Colors.amber),
      StreamStatus.reconnecting => ('RECONNECTING', Colors.orange),
      StreamStatus.error => ('ERROR', Colors.red),
      StreamStatus.stopped => ('STOPPED', Colors.grey),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.2),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontWeight: FontWeight.bold,
          fontSize: 10,
        ),
      ),
    );
  }
}