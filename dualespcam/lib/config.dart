/// Static configuration and default parameters for the Eye Reader app.
class AppConfig {
  AppConfig._();

  static const String defaultOcrApiKey = 'K8411413514392688957';
  static const String ocrEndpoint = 'https://api.ocr.space/parse/image';

  static const int defaultHttpPort = 80;
  static const int defaultStreamPort = 81;
  static const String idPath = '/id';
  static const String streamPath = '/stream';

  static String streamUrl(String ip) => 'http://$ip:$defaultStreamPort$streamPath';
  static String idUrl(String ip) => 'http://$ip:$defaultHttpPort$idPath';

  static const Duration longCloseDuration = Duration(milliseconds: 3000);
  static const Duration shortCloseMinDuration = Duration(milliseconds: 1000);
  static const Duration shortCloseMaxDuration = Duration(milliseconds: 2500);
  static const int openConfirmFrames = 2;

  static const Duration eyeInferenceInterval = Duration(milliseconds: 120);
  static const Duration discoveryRetryInterval = Duration(seconds: 6);

  static const int defaultEyeRotationDegrees = 90;
  static const Duration calibrationOpenDuration = Duration(milliseconds: 2000);
  static const Duration calibrationSettleDuration = Duration(milliseconds: 450);
  static const Duration calibrationClosedDuration = Duration(milliseconds: 2000);
  static const Duration calibrationSampleInterval = Duration(milliseconds: 150);

  static const double defaultConfidence = 0.50;
  static const double defaultSpeechRate = 0.48;
}
