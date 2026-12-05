import 'package:get/get.dart';
import 'package:face_recog_app/app/core/utils/camera_permission_helper.dart';
import 'package:face_recog_app/app/routes/app_pages.dart';

class HomeController extends GetxController {
  Future<void> goToRegister() async {
    final granted = await CameraPermissionHelper.requestCameraPermission();
    if (granted) {
      Get.toNamed(Routes.REGISTER);
    }
  }

  Future<void> goToVerify() async {
    final granted = await CameraPermissionHelper.requestCameraPermission();
    if (granted) {
      Get.toNamed(Routes.VERIFY);
    }
  }
}
