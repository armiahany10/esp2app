/// Static configuration and default parameters for the Eye Reader app.
class AppConfig {
  AppConfig._();

  static const String defaultOcrApiKey = 'K8411413514392688957';
  static const String ocrEndpoint = 'https://api.ocr.space/parse/image';

  static const String eyeModelAssetPath = 'assets/models/ocec_s.onnx';

  static const int defaultHttpPort = 80;
  static const int defaultStreamPort = 81;
  static const String idPath = '/id';
  static const String streamPath = '/stream';

  static String streamUrl(String ip) => 'http://$ip:$defaultStreamPort$streamPath';
  static String idUrl(String ip) => 'http://$ip:$defaultHttpPort$idPath';

  static const Duration longCloseDuration = Duration(milliseconds: 3000);
  static const Duration shortCloseMinDuration = Duration(milliseconds: 800);
  static const Duration closedConfirmDuration = Duration(milliseconds: 200);
  static const Duration openConfirmDuration = Duration(milliseconds: 350);
  static const Duration unknownCancelDuration = Duration(milliseconds: 200);
  static const Duration maxGestureFrameStep = Duration(milliseconds: 350);

  static const Duration eyeInferenceInterval = Duration(milliseconds: 90);
  static const Duration eyeFrameStaleTimeout = Duration(milliseconds: 2000);
  static const Duration discoveryRetryInterval = Duration(seconds: 6);
  static const double probOpenEmaAlpha = 0.65;

  static const double minEyeLuma = 12.0;
  static const double maxEyeLuma = 240.0;
  static const double minEyeLumaStd = 8.0;
  static const double minEyeSkinRatio = 0.20;
  static const double minEyeCenterVerticalGrad = 2.8;
  static const double minEyeHorizontalEdgeRatio = 0.32;

  static const int defaultEyeRotationDegrees = 90;

  static const double defaultConfidence = 0.50;
  static const double defaultSpeechRate = 0.48;
}
