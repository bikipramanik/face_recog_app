import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:face_recog_app/app/core/constants/app_colors.dart';
import 'package:face_recog_app/app/core/utils/image_utils.dart';
import 'package:face_recog_app/app/data/models/registered_face.dart';
import 'package:face_recog_app/app/services/anti_spoof_service.dart';
import 'package:face_recog_app/app/services/face_detection_service.dart';
import 'package:face_recog_app/app/services/face_recognition_service.dart';
import 'package:face_recog_app/app/services/local_face_storage_service.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:image/image.dart' as img;

enum VerifyMode {
  oneToOne,
  oneToMany,
}

enum VerifyStage {
  idle,
  aligning,
  livenessChallenge,
  antiSpoofAndMatch,
  completed,
}

enum LivenessChallenge {
  blink,
  turnHead,
}

class VerifyResult {
  final bool isSuccess;
  final String title;
  final String message;
  final double? similarity;

  const VerifyResult({
    required this.isSuccess,
    required this.title,
    required this.message,
    this.similarity,
  });
}

class VerifyController extends GetxController {
  CameraController? cameraController;
  List<CameraDescription> _cameras = [];
  int _selectedCameraIndex = 0;

  final isCameraInitialized = false.obs;
  final isFrontCamera = true.obs;
  final errorMessage = RxnString();

  final registeredFaces = <RegisteredFace>[].obs;
  final selectedFace = Rxn<RegisteredFace>();
  final verifyMode = VerifyMode.oneToOne.obs;
  final stage = VerifyStage.idle.obs;
  final statusText = 'Select a profile and tap Start Verification'.obs;
  final verifyResult = Rxn<VerifyResult>();

  final _storage = Get.find<LocalFaceStorageService>();
  final _faceDetection = Get.find<FaceDetectionService>();
  final _antiSpoof = Get.find<AntiSpoofService>();
  final _faceRecognition = Get.find<FaceRecognitionService>();

  bool _isStreaming = false;
  bool _isProcessingFrame = false;

  // Active liveness state tracking
  LivenessChallenge _challenge = LivenessChallenge.blink;
  bool _sawEyesOpen = false;
  bool _sawEyesClosed = false;
  bool _sawHeadTurned = false;

  @override
  void onInit() {
    super.onInit();
    loadRegisteredFaces();
    initCameras();
  }

  Future<void> loadRegisteredFaces() async {
    final faces = await _storage.getAllFaces();
    registeredFaces.assignAll(faces);
    if (faces.isNotEmpty && selectedFace.value == null) {
      selectedFace.value = faces.first;
    }
    if (stage.value == VerifyStage.idle) {
      statusText.value = _idleStatusText();
    }
    debugPrint('📋[Verify] Loaded ${faces.length} registered face(s). Selected: ${selectedFace.value?.name}');
  }

  void selectFace(RegisteredFace face) {
    selectedFace.value = face;
    resetVerification();
  }

  void setVerifyMode(VerifyMode mode) {
    if (verifyMode.value == mode) return;
    verifyMode.value = mode;
    resetVerification();
  }

  String _idleStatusText() {
    if (registeredFaces.isEmpty) {
      return 'Register a face first to verify';
    }
    if (verifyMode.value == VerifyMode.oneToMany) {
      return 'Tap Start to identify across ${registeredFaces.length} face(s)';
    }
    final name = selectedFace.value?.name;
    return name == null
        ? 'Select a profile and tap Start Verification'
        : 'Tap Start to verify $name';
  }

  Future<void> initCameras() async {
    isCameraInitialized.value = false;
    errorMessage.value = null;

    try {
      _cameras = await availableCameras();
      if (_cameras.isEmpty) {
        errorMessage.value = 'No cameras found on this device';
        return;
      }

      _selectedCameraIndex = _cameras.indexWhere(
        (cam) => cam.lensDirection == CameraLensDirection.front,
      );
      if (_selectedCameraIndex == -1) {
        _selectedCameraIndex = 0;
      }

      await _initializeController(_cameras[_selectedCameraIndex]);
      debugPrint('📷[Verify] Camera initialized (${_cameras[_selectedCameraIndex].lensDirection.name})');
    } catch (e) {
      debugPrint('❌❌[Verify] Failed to initialize camera: $e');
      errorMessage.value = 'Failed to initialize camera: $e';
    }
  }

  Future<void> _initializeController(CameraDescription description) async {
    final controller = CameraController(
      description,
      ResolutionPreset.high,
      enableAudio: false,
    );
    await controller.initialize();
    cameraController = controller;
    isFrontCamera.value =
        description.lensDirection == CameraLensDirection.front;
    isCameraInitialized.value = true;
  }

  Future<void> switchCamera() async {
    if (_cameras.length < 2) {
      Get.snackbar(
        'Camera',
        'Only one camera detected on this device',
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.black87,
        colorText: Colors.white,
        margin: const EdgeInsets.all(12),
      );
      return;
    }

    await stopVerificationStream();
    resetVerification();
    isCameraInitialized.value = false;
    errorMessage.value = null;
    _selectedCameraIndex = (_selectedCameraIndex + 1) % _cameras.length;

    try {
      await cameraController?.dispose();
      cameraController = null;
      await _initializeController(_cameras[_selectedCameraIndex]);
    } catch (e) {
      errorMessage.value = 'Failed to switch camera: $e';
    }
  }

  Future<void> startVerification() async {
    if (registeredFaces.isEmpty ||
        (verifyMode.value == VerifyMode.oneToOne && selectedFace.value == null)) {
      Get.snackbar(
        'No Profile Selected',
        'Please register or select a person to verify.',
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: AppColors.error,
        colorText: Colors.white,
        margin: const EdgeInsets.all(12),
      );
      return;
    }

    final controller = cameraController;
    if (controller == null || !controller.value.isInitialized) return;
    if (_isStreaming) return;

    verifyResult.value = null;
    _resetLivenessState();
    stage.value = VerifyStage.aligning;
    statusText.value = 'Position your face inside the oval';
    _isStreaming = true;
    final modeDesc = verifyMode.value == VerifyMode.oneToOne
        ? '1-to-1 for ${selectedFace.value!.name}'
        : '1-to-N across ${registeredFaces.length} face(s)';
    debugPrint('🔍[Verify] Started $modeDesc (challenge: ${_challenge.name})');

    await controller.startImageStream(_onCameraFrame);
  }

  Future<void> stopVerificationStream() async {
    if (!_isStreaming) return;
    _isStreaming = false;
    try {
      if (cameraController?.value.isStreamingImages ?? false) {
        await cameraController?.stopImageStream();
      }
    } catch (_) {
      // Ignore stream stop errors during teardown.
    }
  }

  void resetVerification() {
    stopVerificationStream();
    verifyResult.value = null;
    _resetLivenessState();
    stage.value = VerifyStage.idle;
    statusText.value = _idleStatusText();
  }

  void _resetLivenessState() {
    _challenge = math.Random().nextBool()
        ? LivenessChallenge.blink
        : LivenessChallenge.turnHead;
    _sawEyesOpen = false;
    _sawEyesClosed = false;
    _sawHeadTurned = false;
    _isProcessingFrame = false;
  }

  Future<void> _onCameraFrame(CameraImage cameraImage) async {
    if (!_isStreaming || _isProcessingFrame) return;
    if (stage.value == VerifyStage.idle ||
        stage.value == VerifyStage.completed) {
      return;
    }

    _isProcessingFrame = true;
    try {
      final camera = _cameras[_selectedCameraIndex];
      final inputImage = ImageUtils.cameraImageToInputImage(
        cameraImage,
        camera,
      );
      if (inputImage == null) return;

      final faces = await _faceDetection.detectFromInputImage(inputImage);
      if (!_isStreaming) return;

      if (faces.isEmpty) {
        stage.value = VerifyStage.aligning;
        statusText.value = 'No face detected. Look into the oval.';
        return;
      }
      if (faces.length > 1) {
        stage.value = VerifyStage.aligning;
        statusText.value = 'Multiple faces detected. Keep only 1 face.';
        return;
      }

      final face = faces.first;
      final imageSize = inputImage.metadata?.size ??
          Size(cameraImage.width.toDouble(), cameraImage.height.toDouble());

      if (stage.value == VerifyStage.aligning) {
        final qualityError = _faceDetection.validateFaceQuality(face, imageSize);
        if (qualityError != null) {
          statusText.value = qualityError;
          return;
        }
        stage.value = VerifyStage.livenessChallenge;
        statusText.value = _challenge == LivenessChallenge.blink
            ? 'Liveness: Please blink your eyes'
            : 'Liveness: Turn head slightly left or right, then center';
        debugPrint('✅[Verify] Face aligned. Starting active liveness: ${_challenge.name}');
        return;
      }

      if (stage.value == VerifyStage.livenessChallenge) {
        final passed = _checkActiveLiveness(face);
        if (!passed) return;

        debugPrint('✅✅[Verify] Active liveness passed (${_challenge.name})!');
        stage.value = VerifyStage.antiSpoofAndMatch;
        statusText.value = 'Liveness passed! Capturing photo to verify...';

        await _captureAndVerify();
        return;
      }
    } catch (e) {
      debugPrint('❌❌[Verify] Frame processing error: $e');
      await _finishWithResult(
        VerifyResult(
          isSuccess: false,
          title: 'Verification Error',
          message: 'Could not process frame: $e',
        ),
      );
    } finally {
      _isProcessingFrame = false;
    }
  }

  bool _checkActiveLiveness(Face face) {
    if (_challenge == LivenessChallenge.blink) {
      final left = face.leftEyeOpenProbability;
      final right = face.rightEyeOpenProbability;
      if (left == null || right == null) return false;

      if (!_sawEyesOpen && left > 0.65 && right > 0.65) {
        _sawEyesOpen = true;
      } else if (_sawEyesOpen && !_sawEyesClosed && left < 0.28 && right < 0.28) {
        _sawEyesClosed = true;
        debugPrint('👀[Verify] Blink detected (eyes closed), waiting for eyes open...');
      } else if (_sawEyesClosed && left > 0.65 && right > 0.65) {
        return true;
      }
      return false;
    } else {
      final yaw = (face.headEulerAngleY ?? 0).abs();
      if (!_sawHeadTurned && yaw > 14) {
        _sawHeadTurned = true;
        statusText.value = 'Great! Now look straight at the camera';
        debugPrint('🔄[Verify] Head turn detected (yaw=${yaw.toStringAsFixed(1)}°), waiting for center...');
      } else if (_sawHeadTurned && yaw < 8) {
        return true;
      }
      return false;
    }
  }

  /// Stops the live stream, snaps a high-res photo (matching the Register pipeline),
  /// and runs anti-spoof + 1-to-1 embedding comparison.
  Future<void> _captureAndVerify() async {
    await stopVerificationStream();

    final controller = cameraController;
    if (controller == null || !controller.value.isInitialized) {
      await _finishWithResult(
        const VerifyResult(
          isSuccess: false,
          title: 'Verification Failed',
          message: 'Camera is not ready.',
        ),
      );
      return;
    }

    XFile? captured;
    try {
      captured = await controller.takePicture();
      final faces = await _faceDetection.detectFromFile(captured.path);
      if (faces.isEmpty) {
        await _finishWithResult(
          const VerifyResult(
            isSuccess: false,
            title: 'No Face Detected',
            message: 'Keep your face inside the oval and try again.',
          ),
        );
        return;
      }
      if (faces.length > 1) {
        await _finishWithResult(
          const VerifyResult(
            isSuccess: false,
            title: 'Multiple Faces',
            message: 'Only one person should be in frame.',
          ),
        );
        return;
      }

      final imagePath = captured.path;
      final faceBox = faces.first.boundingBox;
      final processed = await Isolate.run(() {
        final bytes = File(imagePath).readAsBytesSync();
        final decoded = img.decodeImage(bytes);
        if (decoded == null) return null;
        final oriented = img.bakeOrientation(decoded);
        return ImageUtils.cropFace(oriented, faceBox);
      });

      if (processed == null) {
        await _finishWithResult(
          const VerifyResult(
            isSuccess: false,
            title: 'Verification Failed',
            message: 'Could not decode captured photo.',
          ),
        );
        return;
      }

      debugPrint('✂️[Verify] Cropped live face: ${processed.width}x${processed.height}');

      final spoofResult = await _antiSpoof.checkLiveness(processed);
      debugPrint('🛡️[Verify] Anti-spoof: isReal=${spoofResult.isReal}, score=${spoofResult.spoofScore}');
      if (!spoofResult.isReal) {
        debugPrint('❌❌[Verify] Spoof detected: ${spoofResult.reason}');
        await _finishWithResult(
          VerifyResult(
            isSuccess: false,
            title: 'Spoof Detected',
            message: spoofResult.reason ??
                'Presentation attack detected. Please use a real live face.',
          ),
        );
        return;
      }

      final liveEmbedding = await _faceRecognition.extractEmbedding(processed);

      if (verifyMode.value == VerifyMode.oneToOne) {
        final target = selectedFace.value;
        if (target == null) return;

        final similarity = _faceRecognition.cosineSimilarity(
          liveEmbedding,
          target.embedding,
        );
        final isMatch = similarity >= FaceRecognitionService.matchThreshold;
        debugPrint(
          isMatch
              ? '✅✅[Verify 1:1] MATCHED ${target.name} (similarity=${similarity.toStringAsFixed(4)})'
              : '❌❌[Verify 1:1] MISMATCH for ${target.name} (similarity=${similarity.toStringAsFixed(4)}, threshold=${FaceRecognitionService.matchThreshold})',
        );

        await _finishWithResult(
          VerifyResult(
            isSuccess: isMatch,
            title: isMatch ? 'Verified: ${target.name}' : 'Face Mismatch',
            message: isMatch
                ? 'Live person confirmed and matched ${target.name}.'
                : 'Live check passed, but face did not match ${target.name}.',
            similarity: similarity,
          ),
        );
      } else {
        RegisteredFace? bestMatch;
        double bestSimilarity = -1.0;

        for (final candidate in registeredFaces) {
          final similarity = _faceRecognition.cosineSimilarity(
            liveEmbedding,
            candidate.embedding,
          );
          if (similarity > bestSimilarity) {
            bestSimilarity = similarity;
            bestMatch = candidate;
          }
        }

        final isMatch = bestMatch != null &&
            bestSimilarity >= FaceRecognitionService.matchThreshold;
        debugPrint(
          isMatch
              ? '✅✅[Verify 1:N] IDENTIFIED ${bestMatch.name} (similarity=${bestSimilarity.toStringAsFixed(4)})'
              : '❌❌[Verify 1:N] NO MATCH (best=${bestMatch?.name}, similarity=${bestSimilarity.toStringAsFixed(4)}, threshold=${FaceRecognitionService.matchThreshold})',
        );

        await _finishWithResult(
          VerifyResult(
            isSuccess: isMatch,
            title: isMatch ? 'Identified: ${bestMatch.name}' : 'No Match Found',
            message: isMatch
                ? 'Live person confirmed and matched ${bestMatch.name}.'
                : 'Live check passed, but face did not match any of the ${registeredFaces.length} registered profile(s).',
            similarity: bestMatch != null ? bestSimilarity : null,
          ),
        );
      }
    } finally {
      if (captured != null) {
        try {
          final file = File(captured.path);
          if (await file.exists()) {
            await file.delete();
          }
        } catch (_) {}
      }
    }
  }

  Future<void> _finishWithResult(VerifyResult result) async {
    await stopVerificationStream();
    stage.value = VerifyStage.completed;
    verifyResult.value = result;
    statusText.value = result.title;
  }

  @override
  void onClose() {
    stopVerificationStream();
    cameraController?.dispose();
    super.onClose();
  }
}
