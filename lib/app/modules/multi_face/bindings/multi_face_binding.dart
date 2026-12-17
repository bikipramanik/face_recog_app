import 'package:face_recog_app/app/modules/multi_face/controllers/multi_face_controller.dart';
import 'package:get/get.dart';

class MultiFaceBinding extends Bindings {
  @override
  void dependencies() {
    Get.lazyPut<MultiFaceController>(() => MultiFaceController());
  }
}
