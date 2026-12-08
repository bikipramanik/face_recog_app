import 'dart:io';
import 'dart:isolate';

import 'package:camera/camera.dart';
import 'package:face_recog_app/app/core/constants/app_colors.dart';
import 'package:face_recog_app/app/core/utils/image_utils.dart';
import 'package:face_recog_app/app/services/anti_spoof_service.dart';
import 'package:face_recog_app/app/services/face_detection_service.dart';
import 'package:face_recog_app/app/services/face_recognition_service.dart';
import 'package:face_recog_app/app/services/local_face_storage_service.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:image/image.dart' as img;

class RegisterController extends GetxController {
  CameraController? cameraController;
  List<CameraDescription> _cameras = [];
  int _selectedCameraIndex = 0;

  final isCameraInitialized = false.obs;
  final isFrontCamera = true.obs;
  final isCapturing = false.obs;
  final isSubmitting = false.obs;
  final errorMessage = RxnString();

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
    final controller = CameraController(description, ResolutionPreset.high, enableAudio: false);
    await controller.initialize();
    cameraController = controller;
    isFrontCamera.value = description.lensDirection == CameraLensDirection.front;
    isCameraInitialized.value = true;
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

  /// Validates face detection, passive anti-spoofing, extracts embedding, and saves locally.
  Future<bool> submitPhoto(XFile image, String name) async {
    isSubmitting.value = true;
    try {
      // Step 1: Run ML Kit face detection on the captured image
      final faces = await _faceDetection.detectFromFile(image.path);
      debugPrint('✅✅[Register] Detected faces count: ${faces.length}');
      if (faces.isEmpty) {
        debugPrint('❌❌[Register] Aborted: no face detected in image.');
        _showError('No face detected. Please retake clearly inside the oval.');
        return false;
      }
      if (faces.length > 1) {
        debugPrint('❌❌[Register] Aborted: multiple faces (${faces.length}) detected.');
        _showError('Multiple faces detected. Only one person should be in frame.');
        return false;
      }

      // Step 2: Decode, fix EXIF rotation, and crop the face in a background isolate
      // so high-res photos never freeze the UI thread.
      debugPrint('[Register] Decoding & cropping image in background isolate...');
      final face = faces.first;
      final imagePath = image.path;
      final faceBox = face.boundingBox;

      final processed = await Isolate.run(() {
        final bytes = File(imagePath).readAsBytesSync();
        final decoded = img.decodeImage(bytes);
        if (decoded == null) return null;
        final oriented = img.bakeOrientation(decoded);
        final faceCrop = ImageUtils.cropFace(oriented, faceBox);
        return (
          faceCrop: faceCrop,
          width: oriented.width,
          height: oriented.height,
        );
      });

      if (processed == null) {
        _showError('Could not read captured image.');
        debugPrint('❌❌[Register] Aborted: Could not read captured image.');
        return false;
      }
      debugPrint('[Register] Decoded image size: ${processed.width}x${processed.height}');

      // Step 3: Check face size and head angle (looking straight at camera)
      final qualityError = _faceDetection.validateFaceQuality(
        face,
        Size(processed.width.toDouble(), processed.height.toDouble()),
      );
      if (qualityError != null) {
        _showError(qualityError);
        debugPrint('❌❌[Register] Aborted: $qualityError');
        return false;
      }

      final faceCrop = processed.faceCrop;
      debugPrint('[Register] Cropped face: ${faceCrop.width}x${faceCrop.height}');

      // Step 5: Run sharpness + passive anti-spoofing model (blocks photos/screens)
      final spoofResult = await _antiSpoof.checkLiveness(faceCrop);
      debugPrint('[Register] Anti-spoof: isReal=${spoofResult.isReal}, score=${spoofResult.spoofScore}');
      if (!spoofResult.isReal) {
        _showError(spoofResult.reason ?? 'Spoof detected. Use a live face.');
        debugPrint('❌❌[Register] Aborted: ${spoofResult.reason}');

        return false;
      }

      // Step 6: Convert the cropped face into a 192-number embedding (face fingerprint)
      final embedding = await _faceRecognition.extractEmbedding(faceCrop);
      debugPrint('[Register] Extracted embedding length: ${embedding.length}');

      // Step 7: Save the name, embedding, and face photo to local SQLite storage
      await _storage.saveFace(name: name, embedding: embedding, sourceImagePath: image.path);
      debugPrint('✅✅[Register] Saved face for $name');

      return true;
    } catch (e) {
      debugPrint('❌❌[Register] Aborted: $e');
      _showError('Registration failed: $e');
      return false;
    } finally {
      isSubmitting.value = false;
    }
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
    cameraController?.dispose();
    super.onClose();
  }
}
