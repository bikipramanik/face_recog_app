import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:face_recog_app/app/core/constants/app_colors.dart';
import 'package:face_recog_app/app/routes/app_pages.dart';
import 'package:face_recog_app/app/services/anti_spoof_service.dart';
import 'package:face_recog_app/app/services/face_detection_service.dart';
import 'package:face_recog_app/app/services/face_recognition_service.dart';
import 'package:face_recog_app/app/services/local_face_storage_service.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  _initServices();
  runApp(
    GetMaterialApp(
      title: 'Face Recognition App',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: AppColors.primary),
        useMaterial3: true,
      ),
      initialRoute: AppPages.INITIAL,
      getPages: AppPages.routes,
    ),
  );
}

void _initServices() {
  Get.put(LocalFaceStorageService(), permanent: true);
  Get.put(FaceDetectionService(), permanent: true);
  final faceRecog = Get.put(FaceRecognitionService(), permanent: true);
  final antiSpoof = Get.put(AntiSpoofService(), permanent: true);
  // Warm up TFLite interpreters in the background so first capture/verify has no load stall.
  faceRecog.ensureLoaded();
  antiSpoof.ensureLoaded();
}
