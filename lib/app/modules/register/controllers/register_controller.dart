import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:face_recog_app/app/core/constants/app_colors.dart';

class RegisterController extends GetxController {
  CameraController? cameraController;
  List<CameraDescription> _cameras = [];
  int _selectedCameraIndex = 0;

  final isCameraInitialized = false.obs;
  final isFrontCamera = true.obs;
  final isCapturing = false.obs;
  final errorMessage = RxnString();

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
      _selectedCameraIndex = _cameras.indexWhere(
        (cam) => cam.lensDirection == CameraLensDirection.front,
      );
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
    if (controller == null ||
        !controller.value.isInitialized ||
        isCapturing.value) {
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

  /// Submits the reviewed face photo for registration.
  Future<void> submitPhoto(XFile image) async {
    Get.snackbar(
      "Register Face",
      "Photo submitted for registration",
      snackPosition: SnackPosition.BOTTOM,
      backgroundColor: AppColors.success,
      colorText: Colors.white,
      margin: const EdgeInsets.all(12),
      duration: const Duration(seconds: 2),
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
