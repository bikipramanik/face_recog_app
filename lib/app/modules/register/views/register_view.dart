import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:face_recog_app/app/core/constants/app_colors.dart';
import 'package:face_recog_app/app/modules/register/controllers/register_controller.dart';
import 'package:face_recog_app/app/widgets/capture_button.dart';
import 'package:face_recog_app/app/widgets/face_guide_overlay.dart';

class RegisterView extends GetView<RegisterController> {
  const RegisterView({super.key});

  Future<void> _handleCapture(BuildContext context) async {
    final readyForReview = await controller.captureCurrentStep();
    if (!context.mounted) return;
    if (!readyForReview) {
      await controller.startGuidanceStream();
      return;
    }

    await _showConfirmationDialog(context);
  }

  Future<void> _handleGalleryPick(BuildContext context) async {
    final readyForReview = await controller.pickFromGalleryForCurrentStep();
    if (!context.mounted) return;
    if (!readyForReview) {
      await controller.startGuidanceStream();
      return;
    }

    await _showConfirmationDialog(context);
  }

  Future<void> _showConfirmationDialog(
    BuildContext context, {
    String initialName = '',
  }) async {
    final result = await showDialog<_ReviewDialogResult?>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ThreePoseReviewDialog(
        samples: Map<RegisterPoseStep, CapturedPoseSample>.from(
          controller.capturedSamples,
        ),
        initialName: initialName,
      ),
    );

    if (!context.mounted) return;

    if (result == null) {
      await controller.discardAllCapturedSamples();
      return;
    }

    if (result.retakeStep != null) {
      await controller.prepareRetakeStep(result.retakeStep!);
      return;
    }

    final name = result.name?.trim() ?? '';
    if (name.isEmpty) return;

    final saved = await controller.saveThreeStepRegistration(name);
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
            'Saved 3 face poses (Front, Left, Right) locally for $name.',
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

            // 3. Top Action Bar + Step Progress Banner
            SafeArea(
              child: Align(
                alignment: Alignment.topCenter,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16.0,
                    vertical: 8.0,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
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
                            onPressed: () async {
                              await controller.discardAllCapturedSamples();
                              Get.back();
                            },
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
                      const SizedBox(height: 10),
                      _StepProgressBanner(controller: controller),
                    ],
                  ),
                ),
              ),
            ),

            // 4. Bottom Controls: Manual Capture + Optional Gallery Upload
            SafeArea(
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 24.0),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CaptureButton(
                        isCapturing: controller.isCapturing.value ||
                            controller.isSubmitting.value,
                        label: _captureLabel(controller.currentStep.value),
                        onTap: () => _handleCapture(context),
                      ),
                      const SizedBox(height: 10),
                      TextButton.icon(
                        onPressed: (controller.isCapturing.value ||
                                controller.isSubmitting.value)
                            ? null
                            : () => _handleGalleryPick(context),
                        style: TextButton.styleFrom(
                          backgroundColor: Colors.black54,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(20),
                            side: const BorderSide(color: Colors.white24),
                          ),
                        ),
                        icon: const Icon(
                          Icons.photo_library_outlined,
                          size: 18,
                          color: AppColors.primaryLight,
                        ),
                        label: const Text(
                          'Upload from Gallery',
                          style: TextStyle(fontSize: 13),
                        ),
                      ),
                    ],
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

  String _captureLabel(RegisterPoseStep step) {
    switch (step) {
      case RegisterPoseStep.front:
        return 'Capture Front (1/3)';
      case RegisterPoseStep.left:
        return 'Capture Left (2/3)';
      case RegisterPoseStep.right:
        return 'Capture Right (3/3)';
    }
  }
}

class _StepProgressBanner extends StatelessWidget {
  final RegisterController controller;

  const _StepProgressBanner({required this.controller});

  @override
  Widget build(BuildContext context) {
    final step = controller.currentStep.value;
    final completed = controller.capturedSamples;
    final isReady = controller.isPoseReady.value;
    final liveMessage = controller.stepStatusText.value;

    IconData stepIcon;
    switch (step) {
      case RegisterPoseStep.front:
        stepIcon = Icons.center_focus_strong_rounded;
        break;
      case RegisterPoseStep.left:
        stepIcon = Icons.turn_slight_left_rounded;
        break;
      case RegisterPoseStep.right:
        stepIcon = Icons.turn_slight_right_rounded;
        break;
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isReady ? AppColors.success : Colors.white12,
          width: isReady ? 1.5 : 1.0,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                isReady ? Icons.check_circle_outline_rounded : stepIcon,
                color: isReady ? AppColors.success : AppColors.primaryLight,
                size: 22,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  controller.stepHeaderText(step),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerLeft,
            child: Text(
              liveMessage,
              style: TextStyle(
                color: isReady ? AppColors.success : AppColors.textMuted,
                fontSize: 13,
                fontWeight: isReady ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: RegisterPoseStep.values.map((s) {
              final isDone = completed.containsKey(s);
              final isCurrent = s == step;
              return Expanded(
                child: Container(
                  height: 5,
                  margin: EdgeInsets.only(
                    right: s == RegisterPoseStep.right ? 0 : 6,
                  ),
                  decoration: BoxDecoration(
                    color: isDone
                        ? AppColors.success
                        : isCurrent
                            ? AppColors.primary
                            : Colors.white24,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }
}

class _ReviewDialogResult {
  final String? name;
  final RegisterPoseStep? retakeStep;

  const _ReviewDialogResult({this.name, this.retakeStep});
}

class _ThreePoseReviewDialog extends StatefulWidget {
  final Map<RegisterPoseStep, CapturedPoseSample> samples;
  final String initialName;

  const _ThreePoseReviewDialog({
    required this.samples,
    this.initialName = '',
  });

  @override
  State<_ThreePoseReviewDialog> createState() => _ThreePoseReviewDialogState();
}

class _ThreePoseReviewDialogState extends State<_ThreePoseReviewDialog> {
  late final TextEditingController _nameController;
  String? _nameError;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.initialName);
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  void _onSubmit() {
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      setState(() => _nameError = 'Please enter a name');
      return;
    }
    Navigator.of(context).pop(_ReviewDialogResult(name: name));
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
      ),
      insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Confirm 3-Pose Registration',
              style: TextStyle(
                color: AppColors.textLight,
                fontSize: 18,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Review all three poses or retake any sample before saving.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textMuted, fontSize: 12),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                _buildPoseTile('Front', RegisterPoseStep.front),
                const SizedBox(width: 8),
                _buildPoseTile('Left', RegisterPoseStep.left),
                const SizedBox(width: 8),
                _buildPoseTile('Right', RegisterPoseStep.right),
              ],
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _nameController,
              textCapitalization: TextCapitalization.words,
              style: const TextStyle(color: AppColors.textLight),
              onChanged: (_) {
                if (_nameError != null) {
                  setState(() => _nameError = null);
                }
              },
              decoration: InputDecoration(
                labelText: 'Full Name',
                hintText: 'Enter person name',
                errorText: _nameError,
                labelStyle: const TextStyle(color: AppColors.textMuted),
                hintStyle: const TextStyle(color: Colors.white38),
                prefixIcon: const Icon(
                  Icons.person_outline_rounded,
                  color: AppColors.primaryLight,
                ),
                filled: true,
                fillColor: Colors.black26,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: Colors.white24),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: Colors.white24),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: AppColors.primary),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.of(context).pop(null),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.textLight,
                      side: const BorderSide(color: Colors.white24),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: const Text('Cancel'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: _onSubmit,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: const Icon(Icons.save_rounded, size: 18),
                    label: const Text('Save'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPoseTile(String label, RegisterPoseStep step) {
    final sample = widget.samples[step];
    return Expanded(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: AspectRatio(
              aspectRatio: 3 / 4,
              child: sample != null
                  ? Image.file(File(sample.imagePath), fit: BoxFit.cover)
                  : Container(
                      color: Colors.black26,
                      child: const Icon(
                        Icons.person_outline,
                        color: Colors.white38,
                      ),
                    ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: const TextStyle(
              color: AppColors.textLight,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(
              _ReviewDialogResult(retakeStep: step),
            ),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              minimumSize: const Size(0, 28),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text(
              'Retake',
              style: TextStyle(fontSize: 11, color: AppColors.primaryLight),
            ),
          ),
        ],
      ),
    );
  }
}
