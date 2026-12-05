import 'package:get/get.dart';

class VerifyController extends GetxController {
  final isFrontCamera = true.obs;
  final isCapturing = false.obs;

  void switchCamera() {
    isFrontCamera.toggle();
    Get.snackbar(
      "Camera Switched",
      isFrontCamera.value ? "Front camera selected" : "Back camera selected",
      snackPosition: SnackPosition.BOTTOM,
      duration: const Duration(seconds: 1),
    );
  }

  void onCaptureTap() {
    Get.snackbar(
      "Verify Face",
      "Verification capture UI triggered",
      snackPosition: SnackPosition.BOTTOM,
      duration: const Duration(seconds: 1),
    );
  }
}
