import 'dart:ui';

import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:get/get.dart';

/// Service that wraps Google ML Kit Face Detection for both still photos and live camera frames.
class FaceDetectionService extends GetxService {
  late final FaceDetector _detector;

  @override
  void onInit() {
    super.onInit();
    // Configure ML Kit face detector with the features needed for registration and liveness
    _detector = FaceDetector(
      options: FaceDetectorOptions(
        enableClassification: true, // Gives eye-open and smiling probabilities (used for blink liveness)
        enableLandmarks: true, // Detects eye, nose, and mouth positions
        enableTracking: true, // Assigns a tracking ID to follow the same face across live frames
        minFaceSize: 0.15, // Ignore tiny background faces smaller than 15% of image width
        performanceMode: FaceDetectorMode.accurate, // Prioritize accuracy over raw speed
      ),
    );
  }

  /// Detects faces in a saved photo file (used during registration).
  Future<List<Face>> detectFromFile(String filePath) {
    final inputImage = InputImage.fromFilePath(filePath);
    return _detector.processImage(inputImage);
  }

  /// Detects faces in a live camera frame (used during real-time verification).
  Future<List<Face>> detectFromInputImage(InputImage inputImage) {
    return _detector.processImage(inputImage);
  }

  /// Checks whether the detected [face] is close enough and facing straight at the camera.
  /// Returns an error message if quality is poor, or `null` if the face passes.
  String? validateFaceQuality(Face face, Size imageSize) {
    // Reject faces that are too small/far away (less than 22% of the image width)
    final box = face.boundingBox;
    if (box.width < imageSize.width * 0.22) {
      return 'Move closer so your face fills the guide.';
    }

    // Check head rotation: Y = turning head left/right (yaw), Z = tilting head sideways (roll)
    final yaw = (face.headEulerAngleY ?? 0).abs();
    final roll = (face.headEulerAngleZ ?? 0).abs();
    if (yaw > 20 || roll > 18) {
      return 'Look straight at the camera.';
    }

    return null;
  }

  @override
  void onClose() {
    // Release native ML Kit detector resources when the service is disposed
    _detector.close();
    super.onClose();
  }
}
