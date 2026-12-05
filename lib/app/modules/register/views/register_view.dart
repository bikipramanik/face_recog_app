import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:face_recog_app/app/core/constants/app_colors.dart';
import 'package:face_recog_app/app/modules/register/controllers/register_controller.dart';
import 'package:face_recog_app/app/widgets/capture_button.dart';
import 'package:face_recog_app/app/widgets/face_guide_overlay.dart';

class RegisterView extends GetView<RegisterController> {
  const RegisterView({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 1. Camera Preview Placeholder
          Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                colors: [Color(0xFF141414), Color(0xFF262626)],
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
              ),
            ),
            child: Obx(
              () => Center(
                child: Text(
                  controller.isFrontCamera.value
                      ? "Front Camera Preview"
                      : "Back Camera Preview",
                  style: const TextStyle(
                    color: Colors.white24,
                    fontSize: 16,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
          ),

          // 2. Oval Face Guide Overlay
          const FaceGuideOverlay(),

          // 3. Top Action Bar: Back Button, Title, and Camera Switch Button
          SafeArea(
            child: Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16.0,
                  vertical: 8.0,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    IconButton(
                      style: IconButton.styleFrom(
                        backgroundColor: Colors.black45,
                        shape: const CircleBorder(),
                      ),
                      icon: const Icon(
                        Icons.arrow_back_ios_new_rounded,
                        color: Colors.white,
                        size: 20,
                      ),
                      onPressed: () => Get.back(),
                    ),
                    const Text(
                      "Register Face",
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        shadows: [
                          Shadow(
                            color: Colors.black87,
                            blurRadius: 8,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: "Switch Camera",
                      style: IconButton.styleFrom(
                        backgroundColor: Colors.black45,
                        shape: const CircleBorder(),
                      ),
                      icon: const Icon(
                        Icons.cameraswitch_rounded,
                        color: Colors.white,
                        size: 24,
                      ),
                      onPressed: controller.switchCamera,
                    ),
                  ],
                ),
              ),
            ),
          ),

          // 4. Bottom Controls: Shutter / Capture Button
          SafeArea(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 30.0),
                child: Obx(
                  () => CaptureButton(
                    isCapturing: controller.isCapturing.value,
                    label: "Tap to Capture & Register",
                    onTap: controller.onCaptureTap,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
