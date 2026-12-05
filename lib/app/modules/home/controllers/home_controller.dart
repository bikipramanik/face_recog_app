import 'package:get/get.dart';
import 'package:face_recog_app/app/routes/app_pages.dart';

class HomeController extends GetxController {
  void goToRegister() {
    Get.toNamed(Routes.REGISTER);
  }

  void goToVerify() {
    Get.toNamed(Routes.VERIFY);
  }
}
