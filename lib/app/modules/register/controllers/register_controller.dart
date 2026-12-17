import 'dart:io';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:face_recog_app/app/core/constants/app_colors.dart';
import 'package:face_recog_app/app/core/utils/image_utils.dart';
import 'package:face_recog_app/app/services/anti_spoof_service.dart';
import 'package:face_recog_app/app/services/face_detection_service.dart';
import 'package:face_recog_app/app/services/face_recognition_service.dart';
import 'package:face_recog_app/app/services/local_face_storage_service.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';

enum RegisterPoseStep {
  front,
  left,
  right,
}

class CapturedPoseSample {
  final RegisterPoseStep step;
  final String imagePath;
  final List<double> embedding;

  const CapturedPoseSample({
    required this.step,
    required this.imagePath,
    required this.embedding,
  });
}

class RegisterController extends GetxController {
  CameraController? cameraController;
  List<CameraDescription> _cameras = [];
  int _selectedCameraIndex = 0;

  final isCameraInitialized = false.obs;
  final isFrontCamera = true.obs;
  final isCapturing = false.obs;
  final isSubmitting = false.obs;
  final errorMessage = RxnString();

  // Three-step guided registration state
  final currentStep = RegisterPoseStep.front.obs;
  final capturedSamples = <RegisterPoseStep, CapturedPoseSample>{}.obs;
  final stepStatusText = 'Look straight at the camera.'.obs;
  final isPoseReady = false.obs;
  final isGuidanceTimedOut = false.obs;

  VoidCallback? onAllStepsCaptured;

  static const Duration _frameThrottleInterval = Duration(milliseconds: 120);
  static const Duration _stepGuidanceTimeout = Duration(seconds: 25);
  static const int _requiredStableFrames = 3;

  bool _isStreaming = false;
  bool _isProcessingFrame = false;
  DateTime? _lastFrameProcessedAt;
  DateTime? _stepStartedAt;
  int _stablePoseFrames = 0;
  final List<double> _yawWindow = [];

  final _faceDetection = Get.find<FaceDetectionService>();
  final _antiSpoof = Get.find<AntiSpoofService>();
  final _faceRecognition = Get.find<FaceRecognitionService>();
  final _storage = Get.find<LocalFaceStorageService>();

  @override
  void onInit() {
    super.onInit();
    initCameras();
  }

  Future<void> initCameras() async {
    isCameraInitialized.value = false;
    errorMessage.value = null;

    try {
      _cameras = await availableCameras();
      if (_cameras.isEmpty) {
        errorMessage.value = "No cameras found on this device";
        return;
      }

      // Default to front camera for face registration
      _selectedCameraIndex = _cameras.indexWhere((cam) => cam.lensDirection == CameraLensDirection.front);
      if (_selectedCameraIndex == -1) {
        _selectedCameraIndex = 0;
      }

      await _initializeController(_cameras[_selectedCameraIndex]);
    } catch (e) {
      errorMessage.value = "Failed to initialize camera: $e";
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
    isFrontCamera.value = description.lensDirection == CameraLensDirection.front;
    isCameraInitialized.value = true;
    await startGuidanceStream();
  }

  Future<void> switchCamera() async {
    if (_cameras.length < 2) {
      Get.snackbar(
        "Camera",
        "Only one camera detected on this device",
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.black87,
        colorText: Colors.white,
        margin: const EdgeInsets.all(12),
      );
      return;
    }

    await stopGuidanceStream();
    isCameraInitialized.value = false;
    errorMessage.value = null;
    _selectedCameraIndex = (_selectedCameraIndex + 1) % _cameras.length;

    try {
      await cameraController?.dispose();
      cameraController = null;
      await _initializeController(_cameras[_selectedCameraIndex]);
    } catch (e) {
      errorMessage.value = "Failed to switch camera: $e";
      Get.snackbar(
        "Error",
        "Failed to switch camera: $e",
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: AppColors.error,
        colorText: Colors.white,
        margin: const EdgeInsets.all(12),
      );
    }
  }

  /// Captures a picture from the active camera and returns it, or null on failure.
  Future<XFile?> capturePhoto() async {
    final controller = cameraController;
    if (controller == null || !controller.value.isInitialized || isCapturing.value) {
      return null;
    }

    isCapturing.value = true;
    try {
      return await controller.takePicture();
    } catch (e) {
      Get.snackbar(
        "Capture Failed",
        "Could not capture photo: $e",
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: AppColors.error,
        colorText: Colors.white,
        margin: const EdgeInsets.all(12),
      );
      return null;
    } finally {
      isCapturing.value = false;
    }
  }

  String stepHeaderText(RegisterPoseStep step) {
    switch (step) {
      case RegisterPoseStep.front:
        return 'Step 1 of 3 – Look Straight';
      case RegisterPoseStep.left:
        return 'Step 2 of 3 – Turn Slightly Left';
      case RegisterPoseStep.right:
        return 'Step 3 of 3 – Turn Slightly Right';
    }
  }

  String stepInstructionText(RegisterPoseStep step) {
    switch (step) {
      case RegisterPoseStep.front:
        return 'Look straight at the camera.';
      case RegisterPoseStep.left:
        return 'Turn your face slightly left.';
      case RegisterPoseStep.right:
        return 'Turn your face slightly right.';
    }
  }

  Future<void> startGuidanceStream() async {
    final controller = cameraController;
    if (controller == null || !controller.value.isInitialized) return;
    if (_isStreaming || allStepsCaptured) return;

    isGuidanceTimedOut.value = false;
    isPoseReady.value = false;
    _stablePoseFrames = 0;
    _yawWindow.clear();
    _lastFrameProcessedAt = null;
    _stepStartedAt = DateTime.now();
    stepStatusText.value = stepInstructionText(currentStep.value);
    _isStreaming = true;

    try {
      await controller.startImageStream(_onGuidanceFrame);
    } catch (e) {
      _isStreaming = false;
      debugPrint('⚠️[Register] Could not start guidance stream: $e');
    }
  }

  Future<void> stopGuidanceStream() async {
    if (!_isStreaming) return;
    _isStreaming = false;
    try {
      if (cameraController?.value.isStreamingImages ?? false) {
        await cameraController?.stopImageStream();
      }
    } catch (_) {}
  }

  Future<void> retryCurrentStepGuidance() async {
    await startGuidanceStream();
  }

  Future<void> _onGuidanceFrame(CameraImage cameraImage) async {
    if (!_isStreaming ||
        _isProcessingFrame ||
        isCapturing.value ||
        isSubmitting.value ||
        allStepsCaptured) {
      return;
    }

    final now = DateTime.now();
    if (_lastFrameProcessedAt != null &&
        now.difference(_lastFrameProcessedAt!) < _frameThrottleInterval) {
      return;
    }
    _lastFrameProcessedAt = now;

    if (_stepStartedAt != null &&
        now.difference(_stepStartedAt!) > _stepGuidanceTimeout) {
      await stopGuidanceStream();
      isGuidanceTimedOut.value = true;
      isPoseReady.value = false;
      stepStatusText.value = 'Timed out. Tap Retry when ready.';
      return;
    }

    _isProcessingFrame = true;
    try {
      final luma = ImageUtils.estimateStreamBrightness(cameraImage);
      if (luma != null) {
        if (luma < ImageUtils.minMeanLuminance) {
          _softResetStability('Please improve the lighting.');
          return;
        }
        if (luma > ImageUtils.maxMeanLuminance) {
          _softResetStability('Too bright. Avoid harsh backlight.');
          return;
        }
      }

      final camera = _cameras[_selectedCameraIndex];
      final inputImage = ImageUtils.cameraImageToInputImage(
        cameraImage,
        camera,
      );
      if (inputImage == null) return;

      final faces = await _faceDetection.detectFromInputImage(inputImage);
      if (!_isStreaming) return;

      if (faces.isEmpty) {
        _softResetStability('Position your face inside the frame.');
        return;
      }
      if (faces.length > 1) {
        _softResetStability('Only one face should be in the frame.');
        return;
      }

      final face = faces.first;
      final imageSize = ImageUtils.uprightImageSize(cameraImage, camera);
      final box = face.boundingBox;

      if (box.width < imageSize.width * 0.24) {
        _softResetStability('Move closer to the camera.');
        return;
      }
      if (box.width > imageSize.width * 0.85) {
        _softResetStability('Move your face a little back.');
        return;
      }

      final marginX = imageSize.width * 0.02;
      final marginY = imageSize.height * 0.02;
      if (box.left < marginX ||
          box.top < marginY ||
          box.right > imageSize.width - marginX ||
          box.bottom > imageSize.height - marginY) {
        _softResetStability('Center your face inside the frame.');
        return;
      }

      final pitch = (face.headEulerAngleX ?? 0).abs();
      final roll = (face.headEulerAngleZ ?? 0).abs();
      if (pitch > 18 || roll > 15) {
        _softResetStability('Keep your head level.');
        return;
      }

      final rawYaw = face.headEulerAngleY;
      if (rawYaw == null) {
        _softResetStability(stepInstructionText(currentStep.value));
        return;
      }

      _yawWindow.add(rawYaw);
      if (_yawWindow.length > 4) {
        _yawWindow.removeAt(0);
      }
      final smoothedYaw =
          _yawWindow.reduce((a, b) => a + b) / _yawWindow.length;

      final step = currentStep.value;
      final poseFeedback = _evaluateStreamPose(step, smoothedYaw);
      if (poseFeedback != null) {
        _softResetStability(poseFeedback);
        return;
      }

      _stablePoseFrames++;
      isPoseReady.value = true;
      stepStatusText.value = 'Hold still...';
      debugPrint(
        '🎯[Register Stream] step=${step.name} smoothedYaw=${smoothedYaw.toStringAsFixed(1)}° '
        'stable=$_stablePoseFrames/$_requiredStableFrames',
      );

      if (_stablePoseFrames >= _requiredStableFrames) {
        _isProcessingFrame = false;
        final readyForReview = await captureCurrentStep();
        if (readyForReview) {
          onAllStepsCaptured?.call();
        } else if (!allStepsCaptured) {
          await startGuidanceStream();
        }
      }
    } catch (e) {
      debugPrint('⚠️[Register Stream] Guidance frame error: $e');
    } finally {
      _isProcessingFrame = false;
    }
  }

  void _softResetStability(String message) {
    // Decrement gradually to avoid resetting progress on a single noisy frame.
    if (_stablePoseFrames > 0) {
      _stablePoseFrames--;
    }
    if (_stablePoseFrames == 0) {
      isPoseReady.value = false;
    }
    stepStatusText.value = message;
  }

  /// Evaluates smoothed [yaw] with a 2° hysteresis grace band once pose is ready.
  String? _evaluateStreamPose(RegisterPoseStep step, double yaw) {
    final frontCam = isFrontCamera.value;
    final grace = isPoseReady.value ? 2.0 : 0.0;

    switch (step) {
      case RegisterPoseStep.front:
        final limit = 6.0 + grace;
        if (yaw.abs() <= limit) return null;
        return 'Look straight at the camera.';

      case RegisterPoseStep.left:
        if (frontCam) {
          if (yaw >= 10.0 - grace && yaw <= 20.0 + grace) return null;
          if (yaw > 20.0 + grace) {
            return 'Turn back slightly toward the center.';
          }
          return 'Turn your face slightly left.';
        } else {
          if (yaw <= -10.0 + grace && yaw >= -20.0 - grace) return null;
          if (yaw < -20.0 - grace) {
            return 'Turn back slightly toward the center.';
          }
          return 'Turn your face slightly left.';
        }

      case RegisterPoseStep.right:
        if (frontCam) {
          if (yaw <= -10.0 + grace && yaw >= -20.0 - grace) return null;
          if (yaw < -20.0 - grace) {
            return 'Turn back slightly toward the center.';
          }
          return 'Turn your face slightly right.';
        } else {
          if (yaw >= 10.0 - grace && yaw <= 20.0 + grace) return null;
          if (yaw > 20.0 + grace) {
            return 'Turn back slightly toward the center.';
          }
          return 'Turn your face slightly right.';
        }
    }
  }

  bool get allStepsCaptured =>
      capturedSamples.containsKey(RegisterPoseStep.front) &&
      capturedSamples.containsKey(RegisterPoseStep.left) &&
      capturedSamples.containsKey(RegisterPoseStep.right);

  /// Captures and validates a photo for the [currentStep], extracts its L2-normalized
  /// embedding, and automatically advances to the next missing step.
  /// Returns `true` when all 3 steps are complete and ready for final confirmation.
  Future<bool> captureCurrentStep() async {
    final step = currentStep.value;
    await stopGuidanceStream();
    final image = await capturePhoto();
    if (image == null) return false;

    isSubmitting.value = true;
    try {
      final embedding = await _extractQualityCheckedEmbedding(
        image,
        poseStep: step,
      );
      if (embedding == null) {
        await discardPhoto(image);
        return false;
      }

      // Replace any previous photo for this step and delete the old temp file.
      final previous = capturedSamples[step];
      if (previous != null && previous.imagePath != image.path) {
        await _deleteFileQuietly(previous.imagePath);
      }

      capturedSamples[step] = CapturedPoseSample(
        step: step,
        imagePath: image.path,
        embedding: embedding,
      );
      capturedSamples.refresh();

      // Advance to the next incomplete step, if any.
      if (!capturedSamples.containsKey(RegisterPoseStep.front)) {
        currentStep.value = RegisterPoseStep.front;
      } else if (!capturedSamples.containsKey(RegisterPoseStep.left)) {
        currentStep.value = RegisterPoseStep.left;
      } else if (!capturedSamples.containsKey(RegisterPoseStep.right)) {
        currentStep.value = RegisterPoseStep.right;
      }
      _stablePoseFrames = 0;
      _yawWindow.clear();
      isPoseReady.value = false;
      _stepStartedAt = DateTime.now();
      stepStatusText.value = allStepsCaptured
          ? 'Perfect! Face captured.'
          : stepInstructionText(currentStep.value);

      return allStepsCaptured;
    } catch (e) {
      debugPrint('❌❌[Register] Step ${step.name} failed: $e');
      await discardPhoto(image);
      _showError('Capture validation failed: $e');
      return false;
    } finally {
      isSubmitting.value = false;
    }
  }

  /// Prepares the controller to retake a specific [step] from the review dialog.
  Future<void> prepareRetakeStep(RegisterPoseStep step) async {
    final existing = capturedSamples.remove(step);
    if (existing != null) {
      await _deleteFileQuietly(existing.imagePath);
    }
    capturedSamples.refresh();
    currentStep.value = step;
    stepStatusText.value = stepInstructionText(step);
    await startGuidanceStream();
  }

  /// Saves all three independent embeddings (front, left, right) to local SQLite storage.
  Future<bool> saveThreeStepRegistration(String name) async {
    final front = capturedSamples[RegisterPoseStep.front];
    final left = capturedSamples[RegisterPoseStep.left];
    final right = capturedSamples[RegisterPoseStep.right];

    if (front == null || left == null || right == null) {
      _showError('Please capture all three poses before saving.');
      return false;
    }

    isSubmitting.value = true;
    final totalSw = Stopwatch()..start();
    try {
      final threeEmbeddings = <List<double>>[
        front.embedding,
        left.embedding,
        right.embedding,
      ];
      final centroid = _l2Centroid(threeEmbeddings);

      await _storage.saveFace(
        name: name,
        embedding: centroid,
        embeddings: threeEmbeddings,
        sourceImagePath: front.imagePath,
      );

      totalSw.stop();
      debugPrint(
        '✅✅[Register] Saved 3-pose registration for $name '
        '(front, left, right | total=${totalSw.elapsedMilliseconds}ms)',
      );
      await discardAllCapturedSamples();
      return true;
    } catch (e) {
      debugPrint('❌❌[Register] Save failed: $e');
      _showError('Could not save registration: $e');
      return false;
    } finally {
      isSubmitting.value = false;
    }
  }

  Future<void> discardAllCapturedSamples() async {
    final paths = capturedSamples.values.map((s) => s.imagePath).toList();
    capturedSamples.clear();
    for (final path in paths) {
      await _deleteFileQuietly(path);
    }
    currentStep.value = RegisterPoseStep.front;
    stepStatusText.value = stepInstructionText(RegisterPoseStep.front);
  }

  Future<void> _deleteFileQuietly(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  /// Validates face detection, passive anti-spoofing, extracts embedding, and saves locally.
  Future<bool> submitPhoto(XFile image, String name) async {
    isSubmitting.value = true;
    final totalSw = Stopwatch()..start();
    try {
      final embedding = await _extractQualityCheckedEmbedding(image);
      if (embedding == null) return false;

      await _storage.saveFace(
        name: name,
        embedding: embedding,
        embeddings: [embedding],
        sourceImagePath: image.path,
      );
      totalSw.stop();
      debugPrint(
        '✅✅[Register] Saved face for $name (total=${totalSw.elapsedMilliseconds}ms)',
      );
      return true;
    } catch (e) {
      debugPrint('❌❌[Register] Aborted: $e');
      _showError('Registration failed: $e');
      return false;
    } finally {
      isSubmitting.value = false;
    }
  }

  /// Multi-sample registration (2-3 quality-checked photos per person).
  /// Stores both individual embeddings and their L2-normalized centroid for experimental comparison.
  Future<bool> submitMultiPhotos(List<XFile> images, String name) async {
    if (images.isEmpty) return false;
    isSubmitting.value = true;
    final totalSw = Stopwatch()..start();
    try {
      final embeddings = <List<double>>[];
      for (final image in images) {
        final emb = await _extractQualityCheckedEmbedding(image);
        if (emb == null) return false;
        embeddings.add(emb);
      }

      final centroid = _l2Centroid(embeddings);
      await _storage.saveFace(
        name: name,
        embedding: centroid,
        embeddings: embeddings,
        sourceImagePath: images.first.path,
      );
      totalSw.stop();
      debugPrint(
        '✅✅[Register] Saved ${embeddings.length} sample(s) for $name '
        '(total=${totalSw.elapsedMilliseconds}ms)',
      );
      return true;
    } catch (e) {
      debugPrint('❌❌[Register] Multi-sample aborted: $e');
      _showError('Registration failed: $e');
      return false;
    } finally {
      isSubmitting.value = false;
    }
  }

  Future<List<double>?> _extractQualityCheckedEmbedding(
    XFile image, {
    RegisterPoseStep? poseStep,
  }) async {
    await Future.wait([
      _antiSpoof.ensureLoaded(),
      _faceRecognition.ensureLoaded(),
    ]);

    // Step 1: Run ML Kit face detection on the captured image.
    final detectSw = Stopwatch()..start();
    final faces = await _faceDetection.detectFromFile(image.path);
    detectSw.stop();
    debugPrint(
      '⏱️[Register] MLKit detect=${detectSw.elapsedMilliseconds}ms, count=${faces.length}',
    );

    if (faces.isEmpty) {
      _showError('No face detected. Please retake clearly inside the oval.');
      return null;
    }
    if (faces.length > 1) {
      _showError('Multiple faces detected. Only one person should be in frame.');
      return null;
    }

    // Step 2: Shared background-isolate decode, EXIF bake, square crop, quality & tensor prep.
    final face = faces.first;
    final prepSw = Stopwatch()..start();
    final prepared = await ImageUtils.prepareFaceFromFile(
      imagePath: image.path,
      faceBox: face.boundingBox,
      recognitionWidth: _faceRecognition.inputWidth,
      recognitionHeight: _faceRecognition.inputHeight,
      antiSpoofWidth: _antiSpoof.inputWidth,
      antiSpoofHeight: _antiSpoof.inputHeight,
    );
    prepSw.stop();
    debugPrint('⏱️[Register] Isolate preprocess=${prepSw.elapsedMilliseconds}ms');

    if (prepared == null) {
      _showError('Could not read captured image.');
      return null;
    }

    // Step 3: Validate face size, edge clipping, pitch/roll, and pose yaw.
    final imageSize = Size(
      prepared.imageWidth.toDouble(),
      prepared.imageHeight.toDouble(),
    );
    debugPrint(
      '📐[Register] Pose=${poseStep?.name ?? 'any'}, '
      'yaw=${face.headEulerAngleY?.toStringAsFixed(1)}°, '
      'pitch=${face.headEulerAngleX?.toStringAsFixed(1)}°, '
      'roll=${face.headEulerAngleZ?.toStringAsFixed(1)}°',
    );

    final String? qualityError;
    final yaw = face.headEulerAngleY ?? 0.0;
    final frontCam = isFrontCamera.value;
    if (poseStep == RegisterPoseStep.front) {
      qualityError = _faceDetection.validateFaceQualityForPose(
        face,
        imageSize,
        minYaw: -6.0,
        maxYaw: 6.0,
        yawErrorMessage: 'Look straight at the camera.',
      );
    } else if (poseStep == RegisterPoseStep.left) {
      // Un-mirrored front camera JPEGs have positive yaw when turning left.
      final minYaw = frontCam ? 9.0 : -21.0;
      final maxYaw = frontCam ? 21.0 : -9.0;
      final overTurned = frontCam ? yaw > maxYaw : yaw < minYaw;
      qualityError = _faceDetection.validateFaceQualityForPose(
        face,
        imageSize,
        minYaw: minYaw,
        maxYaw: maxYaw,
        yawErrorMessage: overTurned
            ? 'Turn back slightly toward the center.'
            : 'Turn your face slightly left.',
      );
    } else if (poseStep == RegisterPoseStep.right) {
      final minYaw = frontCam ? -21.0 : 9.0;
      final maxYaw = frontCam ? -9.0 : 21.0;
      final overTurned = frontCam ? yaw < minYaw : yaw > maxYaw;
      qualityError = _faceDetection.validateFaceQualityForPose(
        face,
        imageSize,
        minYaw: minYaw,
        maxYaw: maxYaw,
        yawErrorMessage: overTurned
            ? 'Turn back slightly toward the center.'
            : 'Turn your face slightly right.',
      );
    } else {
      qualityError = _faceDetection.validateFaceQuality(face, imageSize);
    }

    if (qualityError != null) {
      _showError(qualityError);
      return null;
    }

    // Step 4: Brightness, blur, and passive anti-spoofing check.
    final spoofResult = await _antiSpoof.checkLivenessFromPrepared(prepared);
    debugPrint(
      '🛡️[Register] Anti-spoof: isReal=${spoofResult.isReal}, score=${spoofResult.spoofScore}',
    );
    if (!spoofResult.isReal) {
      _showError(spoofResult.reason ?? 'Spoof detected. Use a live face.');
      return null;
    }

    // Step 5: Extract MobileFaceNet embedding using identical buffer format.
    return _faceRecognition.extractEmbeddingFromBuffer(prepared.recognitionInput);
  }

  List<double> _l2Centroid(List<List<double>> vectors) {
    if (vectors.length == 1) return vectors.first;
    final dim = vectors.first.length;
    final sum = List<double>.filled(dim, 0.0);
    for (final v in vectors) {
      for (int i = 0; i < dim; i++) {
        sum[i] += v[i];
      }
    }
    double normSq = 0.0;
    for (int i = 0; i < dim; i++) {
      normSq += sum[i] * sum[i];
    }
    final norm = math.sqrt(normSq);
    if (norm == 0.0) return vectors.first;
    return sum.map((v) => v / norm).toList();
  }

  void _showError(String message) {
    Get.snackbar(
      'Registration Failed',
      message,
      snackPosition: SnackPosition.BOTTOM,
      backgroundColor: AppColors.error,
      colorText: Colors.white,
      margin: const EdgeInsets.all(12),
      duration: const Duration(seconds: 3),
    );
  }

  /// Deletes a discarded temporary photo file when the user chooses to retake.
  Future<void> discardPhoto(XFile image) async {
    try {
      final file = File(image.path);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // Ignore cleanup errors on temporary camera files.
    }
  }

  @override
  void onClose() {
    stopGuidanceStream();
    discardAllCapturedSamples();
    cameraController?.dispose();
    super.onClose();
  }
}
