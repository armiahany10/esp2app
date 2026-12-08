import 'dart:async';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import '../models/camera.dart';

class MjpegStreamClient {
  final String cameraId;
  final String streamUrl;
  
  final StreamController<StreamState> _stateController = StreamController<StreamState>.broadcast();
  Stream<StreamState> get stateStream => _stateController.stream;
  
  StreamSubscription? _streamSubscription;
  http.Client? _httpClient;
  bool _isRunning = false;
  int _fpsCounter = 0;
  Timer? _fpsTimer;

  MjpegStreamClient({
    required this.cameraId,
    required this.streamUrl,
  });

  Future<void> start() async {
    if (_isRunning) return;
    _isRunning = true;
    _emitState(StreamStatus.connecting);
    _startFpsTimer();
    _streamLoop();
  }

  void stop() {
    _isRunning = false;
    _streamSubscription?.cancel();
    _httpClient?.close();
    _fpsTimer?.cancel();
    _emitState(StreamStatus.stopped);
  }

  void reconnect() {
    stop();
    Future.delayed(const Duration(seconds: 2), () {
      if (!_isRunning) start();
    });
  }

  void _startFpsTimer() {
    _fpsTimer?.cancel();
    _fpsTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      _emitState(null, fps: _fpsCounter);
      _fpsCounter = 0;
    });
  }

  void _streamLoop() {
    if (!_isRunning) return;
    
    _httpClient = http.Client();
    final request = http.Request('GET', Uri.parse(streamUrl));
    
    _streamSubscription = _httpClient!.send(request).asStream().listen(
      (response) {
        if (response.statusCode != 200) {
          _handleError('HTTP ${response.statusCode}');
          return;
        }
        
        _emitState(StreamStatus.streaming);
        _parseMjpegStream(response.stream);
      },
      onError: (error) {
        if (_isRunning) {
          _handleError(error.toString());
        }
      },
      onDone: () {
        if (_isRunning) {
          _handleError('Stream ended');
        }
      },
      cancelOnError: true,
    );
  }

  void _parseMjpegStream(Stream<List<int>> byteStream) {
    final buffer = <int>[];
    const soiMarker = [0xFF, 0xD8]; // Start of Image
    const eoiMarker = [0xFF, 0xD9]; // End of Image

    byteStream.listen(
      (chunk) {
        if (!_isRunning) return;
        buffer.addAll(chunk);
        _processBuffer(buffer, soiMarker, eoiMarker);
      },
      onError: (error) {
        if (_isRunning) _handleError(error.toString());
      },
      onDone: () {
        if (_isRunning) _handleError('Stream closed');
      },
    );
  }

  void _processBuffer(List<int> buffer, List<int> soiMarker, List<int> eoiMarker) {
    int searchIndex = 0;
    
    while (searchIndex < buffer.length - 1) {
      // Find SOI marker
      if (buffer[searchIndex] == soiMarker[0] && buffer[searchIndex + 1] == soiMarker[1]) {
        // Check if we have a complete frame before this SOI
        if (searchIndex > 0) {
          final frameData = Uint8List.fromList(buffer.sublist(0, searchIndex));
          if (frameData.length > 2) {
            _emitFrame(frameData);
          }
        }
        
        // Remove processed data (keep the SOI for next frame)
        buffer.removeRange(0, searchIndex);
        searchIndex = 0;
        continue;
      }
      
      // Find EOI marker
      if (buffer[searchIndex] == eoiMarker[0] && buffer[searchIndex + 1] == eoiMarker[1]) {
        final frameData = Uint8List.fromList(buffer.sublist(0, searchIndex + 2));
        if (frameData.length > 2) {
          _emitFrame(frameData);
        }
        
        // Remove processed data
        buffer.removeRange(0, searchIndex + 2);
        searchIndex = 0;
        continue;
      }
      
      searchIndex++;
    }
  }

  void _emitFrame(Uint8List frameData) {
    _fpsCounter++;
    _emitState(null, frameBytes: frameData);
  }

  void _handleError(String error) {
    _emitState(StreamStatus.reconnecting, error: error);
    _streamSubscription?.cancel();
    _httpClient?.close();
    
    if (_isRunning) {
      Future.delayed(const Duration(seconds: 2), () {
        if (_isRunning) _streamLoop();
      });
    }
  }

  void _emitState(StreamStatus? status, {Uint8List? frameBytes, int? fps, String? error}) {
    _stateController.add(StreamState(
      cameraId: cameraId,
      status: status ?? StreamStatus.connecting,
      frameBytes: frameBytes,
      fps: fps ?? 0,
      error: error,
    ));
  }

  void dispose() {
    stop();
    _stateController.close();
  }
}