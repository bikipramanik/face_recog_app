import 'dart:io';

import 'package:camera/camera.dart';
import 'package:face_recog_app/app/services/local_face_storage_service.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

class MultiFaceController extends GetxController {
  CameraController? cameraController;
  List<CameraDescription> _cameras = [];
  int _selectedCameraIndex = 0;

  final isCameraInitialized = false.obs;
  final isFrontCamera = true.obs;
  final isScanning = false.obs;
  final errorMessage = RxnString();
  final registeredCount = 0.obs;

  final _storage = Get.find<LocalFaceStorageService>();

  @override
  void onInit() {
    super.onInit();
    _loadRegisteredCount();
    initCameras();
  }

  Future<void> _loadRegisteredCount() async {
    final faces = await _storage.getAllFaces();
    registeredCount.value = faces.length;
  }

  /// Discovers available cameras and initializes the default lens.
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
    } catch (e) {
      debugPrint('❌[MultiFace] Failed to initialize camera: $e');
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
    } catch (_) {}
    try {
      await controller.setExposureMode(ExposureMode.auto);
    } catch (_) {}

    cameraController = controller;
    isFrontCamera.value =
        description.lensDirection == CameraLensDirection.front;
    isCameraInitialized.value = true;
  }

  /// Cycles between available cameras (e.g., front and back).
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

    isScanning.value = false;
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

  /// Toggles the UI scanning state (recognition logic will be wired later).
  void toggleScanning() {
    if (!isCameraInitialized.value) return;
    isScanning.value = !isScanning.value;
  }

  @override
  void onClose() {
    cameraController?.dispose();
    super.onClose();
  }
}
