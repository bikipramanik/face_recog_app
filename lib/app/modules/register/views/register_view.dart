import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:face_recog_app/app/core/constants/app_colors.dart';
import 'package:face_recog_app/app/modules/register/controllers/register_controller.dart';
import 'package:face_recog_app/app/widgets/capture_button.dart';
import 'package:face_recog_app/app/widgets/capture_review_dialog.dart';
import 'package:face_recog_app/app/widgets/face_guide_overlay.dart';

class RegisterView extends GetView<RegisterController> {
  const RegisterView({super.key});

  Future<void> _handleCapture(BuildContext context) async {
    final image = await controller.capturePhoto();
    if (image == null || !context.mounted) return;

    final name = await showDialog<String?>(
      context: context,
      barrierDismissible: false,
      builder: (_) => CaptureReviewDialog(
        imagePath: image.path,
        title: 'Review Face Photo',
      ),
    );

    if (name != null && name.isNotEmpty) {
      final saved = await controller.submitPhoto(image, name);
      await controller.discardPhoto(image);
      if (saved && context.mounted) {
        await showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (dialogContext) => AlertDialog(
            backgroundColor: AppColors.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
            ),
            icon: const Icon(
              Icons.check_circle_rounded,
              color: AppColors.success,
              size: 52,
            ),
            title: const Text(
              'Successfully Registered',
              style: TextStyle(
                color: AppColors.textLight,
                fontWeight: FontWeight.bold,
              ),
            ),
            content: Text(
              'Face saved locally for $name.',
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.textMuted),
            ),
            actionsAlignment: MainAxisAlignment.center,
            actions: [
              ElevatedButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 28,
                    vertical: 12,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: const Text('OK'),
              ),
            ],
          ),
        );
        if (context.mounted) {
          Get.back();
        }
      }
    } else {
      await controller.discardPhoto(image);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: Obx(() {
        if (controller.errorMessage.value != null) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24.0),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(
                    Icons.videocam_off_rounded,
                    color: AppColors.error,
                    size: 56,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    controller.errorMessage.value!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: AppColors.textLight,
                      fontSize: 15,
                    ),
                  ),
                  const SizedBox(height: 20),
                  ElevatedButton(
                    onPressed: controller.initCameras,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: Colors.white,
                    ),
                    child: const Text("Retry"),
                  ),
                ],
              ),
            ),
          );
        }

        if (!controller.isCameraInitialized.value ||
            controller.cameraController == null) {
          return const Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                CircularProgressIndicator(color: AppColors.primary),
                SizedBox(height: 16),
                Text(
                  "Opening camera...",
                  style: TextStyle(color: AppColors.textMuted, fontSize: 16),
                ),
              ],
            ),
          );
        }

        final cameraController = controller.cameraController!;
        final cameraValue = cameraController.value;

        return Stack(
          fit: StackFit.expand,
          children: [
            // 1. Live Camera Preview
            ClipRect(
              child: SizedBox.expand(
                child: FittedBox(
                  fit: BoxFit.cover,
                  child: SizedBox(
                    width: cameraValue.previewSize?.height ??
                        MediaQuery.sizeOf(context).width,
                    height: cameraValue.previewSize?.width ??
                        MediaQuery.sizeOf(context).height,
                    child: CameraPreview(cameraController),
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
                  child: CaptureButton(
                    isCapturing: controller.isCapturing.value ||
                        controller.isSubmitting.value,
                    label: "Tap to Capture & Register",
                    onTap: () => _handleCapture(context),
                  ),
                ),
              ),
            ),

            if (controller.isSubmitting.value)
              Container(
                color: Colors.black54,
                child: const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircularProgressIndicator(color: AppColors.primary),
                      SizedBox(height: 14),
                      Text(
                        'Checking face & saving locally...',
                        style: TextStyle(
                          color: AppColors.textLight,
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      }),
    );
  }
}
