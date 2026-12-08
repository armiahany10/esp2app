import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

enum StreamConnectionStatus { stopped, connecting, streaming, reconnecting, error }

/// Streams an HTTP MJPEG feed by scanning JPEG SOI (0xFFD8) and EOI (0xFFD9)
/// markers and keeps [lastFrame] available after [stop].
class MjpegStreamClient {
  static const int _maxBufferBytes = 2 * 1024 * 1024;

  final StreamController<Uint8List> _frameController =
      StreamController<Uint8List>.broadcast();
  final StreamController<StreamConnectionStatus> _statusController =
      StreamController<StreamConnectionStatus>.broadcast();

  http.Client? _httpClient;
  StreamSubscription<List<int>>? _byteSubscription;
  Completer<void>? _activeStreamCompleter;
  bool _running = false;
  bool _disposed = false;
  int _generation = 0;

  StreamConnectionStatus _status = StreamConnectionStatus.stopped;
  Uint8List? _lastFrame;
  int _frameSeq = 0;
  DateTime? _lastFrameAt;

  Stream<Uint8List> get frameStream => _frameController.stream;
  Stream<StreamConnectionStatus> get statusStream => _statusController.stream;
  StreamConnectionStatus get status => _status;
  Uint8List? get lastFrame => _lastFrame;
  int get frameSeq => _frameSeq;
  DateTime? get lastFrameAt => _lastFrameAt;

  void start(String url) {
    if (_disposed) return;
    _running = true;
    _generation++;
    final gen = _generation;

    _closeConnection();
    _runLoop(url, gen);
  }

  void stop() {
    _running = false;
    _generation++;
    _closeConnection();
    _setStatus(StreamConnectionStatus.stopped);
  }

  void _closeConnection() {
    _byteSubscription?.cancel();
    _byteSubscription = null;
    final activeCompleter = _activeStreamCompleter;
    _activeStreamCompleter = null;
    if (activeCompleter != null && !activeCompleter.isCompleted) {
      activeCompleter.complete();
    }
    _httpClient?.close();
    _httpClient = null;
  }

  Future<void> _runLoop(String url, int gen) async {
    int attempt = 0;

    while (_running && !_disposed && gen == _generation) {
      _setStatus(
        attempt == 0
            ? StreamConnectionStatus.connecting
            : StreamConnectionStatus.reconnecting,
      );

      final client = http.Client();
      _httpClient = client;

      try {
        final uri = Uri.parse(url);
        final request = http.Request('GET', uri);
        final response =
            await client.send(request).timeout(const Duration(seconds: 6));

        if (!_running || _disposed || gen != _generation) {
          client.close();
          return;
        }

        if (response.statusCode != 200) {
          throw Exception('HTTP ${response.statusCode}');
        }

        attempt = 0;
        await _consumeStream(response.stream, gen);
      } catch (e) {
        if (!_running || _disposed || gen != _generation) {
          client.close();
          return;
        }
        debugPrint('MJPEG stream error ($url): $e');
        _setStatus(StreamConnectionStatus.error);
      } finally {
        client.close();
        if (_httpClient == client) {
          _httpClient = null;
        }
      }

      if (!_running || _disposed || gen != _generation) return;

      attempt++;
      final backoffSeconds = attempt.clamp(1, 3);
      await Future<void>.delayed(Duration(seconds: backoffSeconds));
    }
  }

  Future<void> _consumeStream(Stream<List<int>> byteStream, int gen) async {
    final buffer = <int>[];
    final completer = Completer<void>();
    _activeStreamCompleter = completer;

    _byteSubscription = byteStream.listen(
      (chunk) {
        if (!_running || _disposed || gen != _generation) {
          if (!completer.isCompleted) completer.complete();
          return;
        }

        buffer.addAll(chunk);

        if (buffer.length > _maxBufferBytes) {
          buffer.clear();
          return;
        }

        Uint8List? latestFrame;
        while (true) {
          final soi = _findMarker(buffer, 0xFF, 0xD8, 0);
          if (soi == -1) {
            if (buffer.length > 2) {
              final lastByte = buffer.last;
              buffer
                ..clear()
                ..add(lastByte);
            }
            break;
          }

          if (soi > 0) {
            buffer.removeRange(0, soi);
          }

          final eoi = _findMarker(buffer, 0xFF, 0xD9, 2);
          if (eoi == -1) {
            break;
          }

          final frameEnd = eoi + 2;
          latestFrame = Uint8List.fromList(buffer.sublist(0, frameEnd));
          buffer.removeRange(0, frameEnd);
        }

        if (latestFrame != null) {
          _lastFrame = latestFrame;
          _frameSeq++;
          _lastFrameAt = DateTime.now();
          if (_status != StreamConnectionStatus.streaming) {
            _setStatus(StreamConnectionStatus.streaming);
          }
          if (!_frameController.isClosed) {
            _frameController.add(latestFrame);
          }
        }
      },
      onError: (Object error) {
        if (!completer.isCompleted) {
          completer.completeError(error);
        }
      },
      onDone: () {
        if (!completer.isCompleted) {
          completer.complete();
        }
      },
      cancelOnError: true,
    );

    await completer.future;
    if (_activeStreamCompleter == completer) {
      _activeStreamCompleter = null;
    }
    await _byteSubscription?.cancel();
    _byteSubscription = null;
  }

  static int _findMarker(List<int> data, int b1, int b2, int start) {
    final limit = data.length - 1;
    for (int i = start; i < limit; i++) {
      if (data[i] == b1 && data[i + 1] == b2) {
        return i;
      }
    }
    return -1;
  }

  void _setStatus(StreamConnectionStatus next) {
    _status = next;
    if (!_statusController.isClosed) {
      _statusController.add(next);
    }
  }

  void dispose() {
    _disposed = true;
    stop();
    _frameController.close();
    _statusController.close();
  }
}
