import 'dart:io';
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

enum MatchStrategy {
  bestIndividual,
  centroid,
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
  final stage = VerifyStage.idle.obs;
  final statusText = 'Tap Start Verification'.obs;
  final verifyResult = Rxn<VerifyResult>();

  final _storage = Get.find<LocalFaceStorageService>();
  final _faceDetection = Get.find<FaceDetectionService>();
  final _antiSpoof = Get.find<AntiSpoofService>();
  final _faceRecognition = Get.find<FaceRecognitionService>();

  static const Duration _frameThrottleInterval = Duration(milliseconds: 120);
  static const Duration _livenessTimeout = Duration(seconds: 12);

  /// Toggle between individual-embedding max and centroid matching for A/B calibration.
  MatchStrategy matchStrategy = MatchStrategy.bestIndividual;

  bool _isStreaming = false;
  bool _isProcessingFrame = false;
  DateTime? _lastFrameProcessedAt;

  // Active liveness state tracking
  LivenessChallenge _challenge = LivenessChallenge.blink;
  DateTime? _livenessStartedAt;
  bool _sawEyesOpen = false;
  bool _sawEyesClosed = false;
  bool _sawHeadTurned = false;
  int _missingEyeProbFrames = 0;
  final List<double> _recentYaws = [];

  @override
  void onInit() {
    super.onInit();
    loadRegisteredFaces();
    initCameras();
  }

  Future<void> loadRegisteredFaces() async {
    final faces = await _storage.getAllFaces();
    registeredFaces.assignAll(faces);
    if (stage.value == VerifyStage.idle) {
      statusText.value = _idleStatusText();
    }
    debugPrint('📋[Verify] Loaded ${faces.length} registered face(s).');
  }

  String _idleStatusText() {
    if (registeredFaces.isEmpty) {
      return 'Register a face first to verify';
    }
    return 'Tap Start to identify across ${registeredFaces.length} face(s)';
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
      imageFormatGroup: Platform.isAndroid
          ? ImageFormatGroup.nv21
          : ImageFormatGroup.bgra8888,
    );
    await controller.initialize();
    try {
      await controller.setFocusMode(FocusMode.auto);
    } catch (_) {
      // Some Android devices do not support explicit focus mode changes.
    }
    try {
      await controller.setExposureMode(ExposureMode.auto);
    } catch (_) {
      // Some Android devices do not support explicit exposure mode changes.
    }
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
    if (registeredFaces.isEmpty) {
      Get.snackbar(
        'No Registered Faces',
        'Please register a face first to verify.',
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
    debugPrint(
      '🔍[Verify] Started 1-to-N across ${registeredFaces.length} face(s) (challenge: ${_challenge.name})',
    );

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
    _livenessStartedAt = null;
    _sawEyesOpen = false;
    _sawEyesClosed = false;
    _sawHeadTurned = false;
    _missingEyeProbFrames = 0;
    _recentYaws.clear();
    _isProcessingFrame = false;
    _lastFrameProcessedAt = null;
  }

  /// Processes each live camera frame for face alignment and active liveness.
  Future<void> _onCameraFrame(CameraImage cameraImage) async {
    // Skip frames if streaming stopped, another frame is in flight, or not actively verifying.
    if (!_isStreaming || _isProcessingFrame) return;
    if (stage.value == VerifyStage.idle ||
        stage.value == VerifyStage.completed) {
      return;
    }

    final now = DateTime.now();
    if (_lastFrameProcessedAt != null &&
        now.difference(_lastFrameProcessedAt!) < _frameThrottleInterval) {
      return;
    }
    _lastFrameProcessedAt = now;

    _isProcessingFrame = true;
    try {
      // Early low-light / overexposure check directly on Y-plane before ML Kit.
      final luma = ImageUtils.estimateStreamBrightness(cameraImage);
      if (luma != null) {
        if (luma < ImageUtils.minMeanLuminance) {
          stage.value = VerifyStage.aligning;
          statusText.value = 'Too dark. Move to brighter lighting.';
          return;
        }
        if (luma > ImageUtils.maxMeanLuminance) {
          stage.value = VerifyStage.aligning;
          statusText.value = 'Too bright or backlit. Adjust lighting.';
          return;
        }
      }

      // Convert the raw camera frame into an ML Kit InputImage and detect faces.
      final camera = _cameras[_selectedCameraIndex];
      final inputImage = ImageUtils.cameraImageToInputImage(
        cameraImage,
        camera,
      );
      if (inputImage == null) return;

      final faces = await _faceDetection.detectFromInputImage(inputImage);
      if (!_isStreaming) return;

      // Require exactly one face in frame before advancing.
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
      // Use upright dimensions matching ML Kit's rotated boundingBox coordinates.
      final imageSize = ImageUtils.uprightImageSize(cameraImage, camera);

      // Stage 1: Ensure the face is properly centered, sized, and clear.
      if (stage.value == VerifyStage.aligning) {
        final qualityError = _faceDetection.validateFaceQuality(face, imageSize);
        if (qualityError != null) {
          statusText.value = qualityError;
          return;
        }
        stage.value = VerifyStage.livenessChallenge;
        _livenessStartedAt = DateTime.now();
        statusText.value = _challenge == LivenessChallenge.blink
            ? 'Liveness: Please blink your eyes'
            : 'Liveness: Turn head slightly left or right, then center';
        debugPrint('✅[Verify] Face aligned. Starting active liveness: ${_challenge.name}');
        return;
      }

      // Stage 2: Wait for the user to complete the blink or head-turn challenge.
      if (stage.value == VerifyStage.livenessChallenge) {
        final startedAt = _livenessStartedAt;
        if (startedAt != null &&
            DateTime.now().difference(startedAt) > _livenessTimeout) {
          debugPrint('⏱️[Verify] Active liveness timed out (${_challenge.name}).');
          await _finishWithResult(
            const VerifyResult(
              isSuccess: false,
              title: 'Liveness Timed Out',
              message: 'Could not confirm liveness in time. Please try again in good lighting.',
            ),
          );
          return;
        }

        final passed = _checkActiveLiveness(face);
        if (!passed) return;

        debugPrint('✅✅[Verify] Active liveness passed (${_challenge.name})!');
        stage.value = VerifyStage.antiSpoofAndMatch;
        statusText.value = 'Liveness passed! Capturing photo to verify...';

        // Stop streaming, snap a high-res photo, and run anti-spoof + 1:N matching.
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
      if (left == null || right == null) {
        _missingEyeProbFrames++;
        if (_missingEyeProbFrames >= 5) {
          // Controlled fallback when glasses/lighting hide eye probabilities.
          _challenge = LivenessChallenge.turnHead;
          _sawHeadTurned = false;
          _recentYaws.clear();
          statusText.value =
              'Turn head slightly left or right, then center';
          debugPrint(
            '🔄[Verify] Eye probabilities unavailable for $_missingEyeProbFrames frames; '
            'falling back to turnHead challenge.',
          );
        }
        return false;
      }
      _missingEyeProbFrames = 0;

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
      final rawYaw = face.headEulerAngleY;
      if (rawYaw == null) return false;
      _recentYaws.add(rawYaw.abs());
      if (_recentYaws.length > 3) {
        _recentYaws.removeAt(0);
      }
      final smoothedYaw =
          _recentYaws.reduce((a, b) => a + b) / _recentYaws.length;

      if (!_sawHeadTurned && smoothedYaw > 14) {
        _sawHeadTurned = true;
        statusText.value = 'Great! Now look straight at the camera';
        debugPrint(
          '🔄[Verify] Head turn detected (yaw=${smoothedYaw.toStringAsFixed(1)}°), '
          'waiting for center...',
        );
      } else if (_sawHeadTurned && smoothedYaw < 8) {
        return true;
      }
      return false;
    }
  }

  /// Stops the live stream, snaps a high-res photo (matching the Register pipeline),
  /// and runs anti-spoof + 1-to-N embedding comparison.
  Future<void> _captureAndVerify() async {
    // Stop live frame streaming before taking a still photo.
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
    final totalSw = Stopwatch()..start();
    try {
      await Future.wait([
        _antiSpoof.ensureLoaded(),
        _faceRecognition.ensureLoaded(),
      ]);

      // Snap a photo and verify exactly one face is present.
      final snapSw = Stopwatch()..start();
      captured = await controller.takePicture();
      snapSw.stop();

      final detectSw = Stopwatch()..start();
      final faces = await _faceDetection.detectFromFile(captured.path);
      detectSw.stop();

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

      // Shared background-isolate decode, EXIF bake, square crop, quality & tensor prep.
      final prepSw = Stopwatch()..start();
      final prepared = await ImageUtils.prepareFaceFromFile(
        imagePath: captured.path,
        faceBox: faces.first.boundingBox,
        recognitionWidth: _faceRecognition.inputWidth,
        recognitionHeight: _faceRecognition.inputHeight,
        antiSpoofWidth: _antiSpoof.inputWidth,
        antiSpoofHeight: _antiSpoof.inputHeight,
      );
      prepSw.stop();

      if (prepared == null) {
        await _finishWithResult(
          const VerifyResult(
            isSuccess: false,
            title: 'Verification Failed',
            message: 'Could not decode captured photo.',
          ),
        );
        return;
      }

      // Run brightness, blur, and passive anti-spoof check.
      final spoofResult = await _antiSpoof.checkLivenessFromPrepared(prepared);
      debugPrint(
        '🛡️[Verify] Anti-spoof: isReal=${spoofResult.isReal}, score=${spoofResult.spoofScore}',
      );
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

      // Extract the live face embedding and find the closest registered match (1:N).
      final liveEmbedding = await _faceRecognition.extractEmbeddingFromBuffer(
        prepared.recognitionInput,
      );

      RegisteredFace? bestMatch;
      double bestSimilarity = -1.0;
      double secondBestSimilarity = -1.0;

      for (final candidate in registeredFaces) {
        final centroidSim = _faceRecognition.cosineSimilarity(
          liveEmbedding,
          candidate.embedding,
        );
        double maxIndivSim = -1.0;
        for (final sampleEmb in candidate.embeddings) {
          final sim = _faceRecognition.cosineSimilarity(liveEmbedding, sampleEmb);
          if (sim > maxIndivSim) {
            maxIndivSim = sim;
          }
        }
        final effectiveSim = matchStrategy == MatchStrategy.bestIndividual
            ? maxIndivSim
            : centroidSim;

        debugPrint(
          '📊[Verify 1:N] ${candidate.name}: indiv=${maxIndivSim.toStringAsFixed(4)}, '
          'centroid=${centroidSim.toStringAsFixed(4)} (${candidate.embeddings.length} sample(s))',
        );

        if (effectiveSim > bestSimilarity) {
          secondBestSimilarity = bestSimilarity;
          bestSimilarity = effectiveSim;
          bestMatch = candidate;
        } else if (effectiveSim > secondBestSimilarity) {
          secondBestSimilarity = effectiveSim;
        }
      }

      totalSw.stop();
      final margin = secondBestSimilarity > -1.0
          ? bestSimilarity - secondBestSimilarity
          : 0.0;
      debugPrint(
        '⏱️[Verify] snap=${snapSw.elapsedMilliseconds}ms | '
        'detect=${detectSw.elapsedMilliseconds}ms | '
        'prep=${prepSw.elapsedMilliseconds}ms | '
        'total=${totalSw.elapsedMilliseconds}ms | '
        'margin=${margin.toStringAsFixed(4)}',
      );

      // Accept the match only if the top similarity meets the threshold.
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
    } finally {
      // Always delete the temporary captured image file.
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
