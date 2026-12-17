import 'package:face_recog_app/app/core/constants/app_colors.dart';
import 'package:face_recog_app/app/core/utils/camera_permission_helper.dart';
import 'package:face_recog_app/app/data/models/registered_face.dart';
import 'package:face_recog_app/app/routes/app_pages.dart';
import 'package:face_recog_app/app/services/local_face_storage_service.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

class HomeController extends GetxController {
  final _storage = Get.find<LocalFaceStorageService>();
  final registeredFaces = <RegisteredFace>[].obs;

  @override
  void onInit() {
    super.onInit();
    loadRegisteredFaces();
  }

  Future<void> loadRegisteredFaces() async {
    final faces = await _storage.getAllFaces();
    registeredFaces.assignAll(faces);
  }

  Future<void> deleteFace(RegisteredFace face) async {
    if (face.id == null) return;
    await _storage.deleteFace(face.id!);
    await loadRegisteredFaces();
  }

  Future<void> goToRegister() async {
    final granted = await CameraPermissionHelper.requestCameraPermission();
    if (granted) {
      await Get.toNamed(Routes.REGISTER);
      await loadRegisteredFaces();
    }
  }

  Future<void> goToVerify() async {
    final faces = await _storage.getAllFaces();
    if (faces.isEmpty) {
      debugPrint('⚠️⚠️[Home] Verify blocked: no registered faces found in local storage.');
      Get.dialog(
        AlertDialog(
          backgroundColor: AppColors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          icon: const Icon(
            Icons.person_off_rounded,
            color: AppColors.error,
            size: 44,
          ),
          title: const Text(
            'No Face Registered',
            style: TextStyle(
              color: AppColors.textLight,
              fontWeight: FontWeight.bold,
            ),
          ),
          content: const Text(
            'Please register at least one face before verifying.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.textMuted),
          ),
          actionsAlignment: MainAxisAlignment.spaceEvenly,
          actions: [
            OutlinedButton(
              onPressed: () => Get.back(),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.textLight,
                side: const BorderSide(color: Colors.white24),
              ),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () {
                Get.back();
                goToRegister();
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
              ),
              child: const Text('Register Face'),
            ),
          ],
        ),
      );
      return;
    }

    final granted = await CameraPermissionHelper.requestCameraPermission();
    if (granted) {
      Get.toNamed(Routes.VERIFY);
    }
  }

  Future<void> goToMultiFace() async {
    final granted = await CameraPermissionHelper.requestCameraPermission();
    if (granted) {
      Get.toNamed(Routes.MULTI_FACE);
    }
  }
}
