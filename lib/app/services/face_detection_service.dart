import 'dart:ui';

import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:get/get.dart';

/// Service that wraps Google ML Kit Face Detection for both still photos and live camera frames.
class FaceDetectionService extends GetxService {
  static const double multiFaceMinFaceSize = 0.08;

  late final FaceDetector _accurateDetector;
  late final FaceDetector _streamDetector;
  late final FaceDetector _multiFaceDetector;

  @override
  void onInit() {
    super.onInit();
    // Accurate detector for still photos (registration & final verification crop).
    _accurateDetector = FaceDetector(
      options: FaceDetectorOptions(
        enableClassification: true,
        enableLandmarks: true,
        enableTracking: true,
        minFaceSize: 0.15,
        performanceMode: FaceDetectorMode.accurate,
      ),
    );

    // Fast detector for live stream alignment and active liveness.
    _streamDetector = FaceDetector(
      options: FaceDetectorOptions(
        enableClassification: true,
        enableLandmarks: false,
        enableTracking: true,
        minFaceSize: 0.20,
        performanceMode: FaceDetectorMode.fast,
      ),
    );

    // Fast multi-face detector tuned for 1-2m group distances.
    _multiFaceDetector = FaceDetector(
      options: FaceDetectorOptions(
        enableClassification: false,
        enableLandmarks: false,
        enableTracking: true,
        minFaceSize: multiFaceMinFaceSize,
        performanceMode: FaceDetectorMode.fast,
      ),
    );
  }

  /// Detects faces in a saved photo file (used during registration and final verification).
  Future<List<Face>> detectFromFile(String filePath) {
    final inputImage = InputImage.fromFilePath(filePath);
    return _accurateDetector.processImage(inputImage);
  }

  /// Detects faces in a live camera frame (used during real-time alignment & liveness).
  Future<List<Face>> detectFromInputImage(InputImage inputImage) {
    return _streamDetector.processImage(inputImage);
  }

  /// Detects multiple faces in a live camera frame for real-time multi-face recognition.
  Future<List<Face>> detectMultiFacesFromInputImage(InputImage inputImage) {
    return _multiFaceDetector.processImage(inputImage);
  }

  /// Checks whether the detected [face] is well-sized, unclipped, and facing straight.
  /// Returns a user-facing guidance message if quality is poor, or `null` if it passes.
  String? validateFaceQuality(Face face, Size imageSize) {
    return validateFaceQualityForPose(
      face,
      imageSize,
      minYaw: -18,
      maxYaw: 18,
    );
  }

  /// Checks face size, edge clipping, pitch/roll, and whether yaw falls within [minYaw, maxYaw].
  String? validateFaceQualityForPose(
    Face face,
    Size imageSize, {
    required double minYaw,
    required double maxYaw,
    String? yawErrorMessage,
  }) {
    final box = face.boundingBox;
    if (box.width < imageSize.width * 0.24) {
      return 'Move closer so your face fills the guide.';
    }
    if (box.width > imageSize.width * 0.85) {
      return 'Move slightly further back from the camera.';
    }

    // Reject partially visible faces clipped by the frame edges.
    final marginX = imageSize.width * 0.02;
    final marginY = imageSize.height * 0.02;
    if (box.left < marginX ||
        box.top < marginY ||
        box.right > imageSize.width - marginX ||
        box.bottom > imageSize.height - marginY) {
      return 'Center your entire face inside the oval.';
    }

    // Check head pose: pitch (X), roll (Z), and yaw (Y).
    final pitch = (face.headEulerAngleX ?? 0).abs();
    final roll = (face.headEulerAngleZ ?? 0).abs();
    if (pitch > 18 || roll > 15) {
      return 'Keep your head level and avoid tilting up or down.';
    }

    final yaw = face.headEulerAngleY;
    if (yaw == null) {
      return 'Could not measure head angle. Hold steady in good lighting.';
    }
    if (yaw < minYaw || yaw > maxYaw) {
      return yawErrorMessage ?? 'Look straight at the camera.';
    }

    return null;
  }

  @override
  void onClose() {
    _accurateDetector.close();
    _streamDetector.close();
    _multiFaceDetector.close();
    super.onClose();
  }
}
