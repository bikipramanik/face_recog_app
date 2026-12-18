import 'dart:io';

import 'package:face_recog_app/app/core/constants/app_colors.dart';
import 'package:face_recog_app/app/modules/register/controllers/register_controller.dart';
import 'package:face_recog_app/app/widgets/face_id_circle_viewport.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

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
    String initialPersonId = '',
  }) async {
    final result = await showDialog<_ReviewDialogResult?>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ThreePoseReviewDialog(
        samples: Map<RegisterPoseStep, CapturedPoseSample>.from(
          controller.capturedSamples,
        ),
        initialName: initialName,
        initialPersonId: initialPersonId,
      ),
    );

    if (!context.mounted) return;

    if (result == null) {
      await controller.discardAllCapturedSamples();
      await controller.startGuidanceStream();
      return;
    }

    if (result.retakeStep != null) {
      await controller.prepareRetakeStep(result.retakeStep!);
      return;
    }

    final name = result.name?.trim() ?? '';
    final personId = result.personId?.trim() ?? '';
    if (name.isEmpty || personId.isEmpty) return;

    final idTaken = await controller.personIdExists(personId);
    if (!context.mounted) return;
    if (idTaken) {
      Get.snackbar(
        'Duplicate Person ID',
        'Person ID "$personId" is already registered. Please use a unique ID.',
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: AppColors.error,
        colorText: Colors.white,
        margin: const EdgeInsets.all(12),
      );
      await _showConfirmationDialog(
        context,
        initialName: name,
        initialPersonId: personId,
      );
      return;
    }

    int? updateExistingId;
    String savePersonId = personId;
    final duplicate = await controller.findDuplicateFaceMatch();
    if (!context.mounted) return;
    if (duplicate != null) {
      final shouldUpdate = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogCtx) => AlertDialog(
          backgroundColor: AppColors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          icon: const Icon(
            Icons.warning_amber_rounded,
            color: Colors.amber,
            size: 46,
          ),
          title: const Text(
            'Duplicate Face Detected',
            style: TextStyle(
              color: AppColors.textLight,
              fontWeight: FontWeight.bold,
            ),
          ),
          content: Text(
            'This face looks like ${duplicate.name} (${duplicate.personId}). Update that person or cancel?',
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.textMuted),
          ),
          actionsAlignment: MainAxisAlignment.spaceEvenly,
          actions: [
            OutlinedButton(
              onPressed: () => Navigator.of(dialogCtx).pop(false),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.textLight,
                side: const BorderSide(color: Colors.white24),
              ),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(dialogCtx).pop(true),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
              ),
              child: const Text('Update'),
            ),
          ],
        ),
      );
      if (!context.mounted) return;
      if (shouldUpdate != true) {
        await controller.discardAllCapturedSamples();
        await controller.startGuidanceStream();
        return;
      }
      updateExistingId = duplicate.id;
      savePersonId = duplicate.personId;
    }

    final saved = await controller.saveThreeStepRegistration(
      name,
      personId: savePersonId,
      updateExistingId: updateExistingId,
    );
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
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: const Color(0xFF0D1015),
        body: SafeArea(
          child: Stack(
            children: [
              Column(
                children: [
                  _buildTopHud(),
                  const SizedBox(height: 10),
                  _buildTimelineStepper(),
                  const SizedBox(height: 12),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Obx(
                          () => FaceIdCircleViewport(
                            cameraController: controller.cameraController,
                            isCameraInitialized:
                                controller.isCameraInitialized.value,
                            errorMessage: controller.errorMessage.value,
                            onRetryCamera: controller.initCameras,
                            isReady: controller.isPoseReady.value,
                            isScanning: controller.isCapturing.value ||
                                controller.isSubmitting.value,
                            isComplete: controller.allStepsCaptured,
                            statusBadgeText: controller.isPoseReady.value
                                ? 'Pose Ready'
                                : 'Position Face',
                          ),
                        ),
                        const SizedBox(height: 14),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          child: _buildStudioPoseCard(),
                        ),
                        const SizedBox(height: 8),
                        const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 24),
                          child: Text(
                            'For attendance use, register with the rear camera at about 1 metre.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Colors.white60,
                              fontSize: 11.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  _buildBottomControlDock(context),
                ],
              ),
              Obx(() {
                if (!controller.isSubmitting.value) {
                  return const SizedBox.shrink();
                }
                return Container(
                  color: Colors.black54,
                  child: const Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(color: AppColors.primary),
                        SizedBox(height: 14),
                        Text(
                          'Validating face & extracting embedding...',
                          style: TextStyle(
                            color: AppColors.textLight,
                            fontSize: 15,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTopHud() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Row(
        children: [
          _buildGlassIconBtn(
            icon: Icons.close_rounded,
            tooltip: 'Close Camera',
            onTap: () async {
              await controller.discardAllCapturedSamples();
              Get.back();
            },
          ),
          const SizedBox(width: 12),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Register Face',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
                SizedBox(height: 2),
                Text(
                  '3-Pose On-Device Enrollment',
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.white70,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          Obx(() {
            if (!controller.isCameraInitialized.value) {
              return const SizedBox.shrink();
            }
            return Padding(
              padding: const EdgeInsets.only(right: 8),
              child: _buildGlassIconBtn(
                icon: Icons.cameraswitch_rounded,
                tooltip: 'Switch Camera',
                onTap: controller.switchCamera,
              ),
            );
          }),
          _buildGlassIconBtn(
            icon: Icons.refresh_rounded,
            tooltip: 'Reset Poses',
            onTap: () async {
              await controller.discardAllCapturedSamples();
              await controller.startGuidanceStream();
            },
          ),
        ],
      ),
    );
  }

  Widget _buildGlassIconBtn({
    required IconData icon,
    required VoidCallback onTap,
    required String tooltip,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.10),
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
          ),
          child: Icon(icon, size: 19, color: Colors.white),
        ),
      ),
    );
  }

  Widget _buildTimelineStepper() {
    return Obx(() {
      final active = controller.currentStep.value;
      final complete = controller.allStepsCaptured;
      final steps = RegisterPoseStep.values;

      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Row(
          children: List.generate(steps.length * 2 - 1, (index) {
            if (index.isOdd) {
              final leftStep = steps[index ~/ 2];
              final leftDone = controller.capturedSamples.containsKey(leftStep);
              return Expanded(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 250),
                  height: 2.5,
                  margin: const EdgeInsets.symmetric(horizontal: 6),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(2),
                    color: leftDone
                        ? const Color(0xFF22C55E)
                        : Colors.white.withValues(alpha: 0.16),
                  ),
                ),
              );
            }

            final step = steps[index ~/ 2];
            final done = controller.capturedSamples.containsKey(step);
            final isSelected = active == step && !complete;

            return GestureDetector(
              onTap: () => controller.prepareRetakeStep(step),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 220),
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: done
                          ? const Color(0xFF16A34A)
                          : (isSelected
                              ? AppColors.primaryDark
                              : Colors.white.withValues(alpha: 0.1)),
                      border: Border.all(
                        color: done
                            ? const Color(0xFF4ADE80)
                            : (isSelected
                                ? AppColors.primaryLight
                                : Colors.white.withValues(alpha: 0.22)),
                        width: isSelected ? 2 : 1,
                      ),
                    ),
                    child: Icon(
                      done ? Icons.check_rounded : _stepIcon(step),
                      size: 16,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _stepShortLabel(step),
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: isSelected || done
                          ? FontWeight.w700
                          : FontWeight.w500,
                      color: done
                          ? const Color(0xFF4ADE80)
                          : (isSelected
                              ? AppColors.primaryLight
                              : Colors.white60),
                    ),
                  ),
                ],
              ),
            );
          }),
        ),
      );
    });
  }

  Widget _buildStudioPoseCard() {
    return Obx(() {
      final step = controller.currentStep.value;
      final complete = controller.allStepsCaptured;
      final ready = controller.isPoseReady.value;
      final status = controller.stepStatusText.value;

      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: const Color(0xFF171B22),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: (complete || ready)
                ? const Color(0xFF22C55E).withValues(alpha: 0.45)
                : Colors.white.withValues(alpha: 0.12),
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: (complete || ready)
                    ? const Color(0xFF16A34A)
                    : AppColors.primaryDark,
                shape: BoxShape.circle,
              ),
              child: Icon(
                complete ? Icons.check_rounded : _stepIcon(step),
                color: Colors.white,
                size: 18,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    complete
                        ? 'All 3 Poses Captured'
                        : controller.stepHeaderText(step),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    status,
                    style: TextStyle(
                      color: ready
                          ? const Color(0xFF4ADE80)
                          : Colors.white.withValues(alpha: 0.72),
                      fontSize: 12,
                      fontWeight: ready ? FontWeight.w600 : FontWeight.normal,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    });
  }

  Widget _buildBottomControlDock(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 14),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      decoration: BoxDecoration(
        color: const Color(0xFF171B22),
        borderRadius: BorderRadius.circular(26),
        border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
      ),
      child: Obx(() {
        final complete = controller.allStepsCaptured;
        final capturing = controller.isCapturing.value;
        final submitting = controller.isSubmitting.value;
        final ready = controller.isPoseReady.value;
        final step = controller.currentStep.value;
        final count = controller.capturedSamples.length;
        final busy = capturing || submitting;

        if (complete) {
          return SizedBox(
            width: double.infinity,
            height: 50,
            child: ElevatedButton.icon(
              onPressed: busy ? null : () => _showConfirmationDialog(context),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF16A34A),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                ),
              ),
              icon: const Icon(Icons.verified_user_rounded, size: 20),
              label: const Text(
                'Review & Save Registration',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
            ),
          );
        }

        return Row(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '$count / 3',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
                Text(
                  'Poses',
                  style: TextStyle(
                    fontSize: 11,
                    color: Colors.white.withValues(alpha: 0.6),
                  ),
                ),
              ],
            ),
            const Spacer(),
            GestureDetector(
              onTap: busy ? null : () => _handleCapture(context),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                width: 64,
                height: 64,
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: ready
                        ? const Color(0xFF22C55E)
                        : AppColors.primaryLight.withValues(alpha: 0.65),
                    width: 3,
                  ),
                ),
                child: Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: ready
                          ? const [Color(0xFF22C55E), Color(0xFF16A34A)]
                          : const [AppColors.primary, AppColors.primaryDark],
                    ),
                  ),
                  child: busy
                      ? const Padding(
                          padding: EdgeInsets.all(16),
                          child: CircularProgressIndicator(
                            strokeWidth: 2.5,
                            color: Colors.white,
                          ),
                        )
                      : Icon(
                          _stepIcon(step),
                          color: Colors.white,
                          size: 26,
                        ),
                ),
              ),
            ),
            const Spacer(),
            TextButton.icon(
              onPressed: busy ? null : () => _handleGalleryPick(context),
              style: TextButton.styleFrom(
                backgroundColor: Colors.white.withValues(alpha: 0.08),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              icon: const Icon(
                Icons.photo_library_outlined,
                size: 16,
                color: AppColors.primaryLight,
              ),
              label: const Text(
                'Gallery',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        );
      }),
    );
  }

  IconData _stepIcon(RegisterPoseStep step) {
    switch (step) {
      case RegisterPoseStep.front:
        return Icons.center_focus_strong_rounded;
      case RegisterPoseStep.left:
        return Icons.turn_slight_left_rounded;
      case RegisterPoseStep.right:
        return Icons.turn_slight_right_rounded;
    }
  }

  String _stepShortLabel(RegisterPoseStep step) {
    switch (step) {
      case RegisterPoseStep.front:
        return 'Front';
      case RegisterPoseStep.left:
        return 'Left';
      case RegisterPoseStep.right:
        return 'Right';
    }
  }
}

class _ReviewDialogResult {
  final String? name;
  final String? personId;
  final RegisterPoseStep? retakeStep;

  const _ReviewDialogResult({this.name, this.personId, this.retakeStep});
}

class _ThreePoseReviewDialog extends StatefulWidget {
  final Map<RegisterPoseStep, CapturedPoseSample> samples;
  final String initialName;
  final String initialPersonId;

  const _ThreePoseReviewDialog({
    required this.samples,
    this.initialName = '',
    this.initialPersonId = '',
  });

  @override
  State<_ThreePoseReviewDialog> createState() => _ThreePoseReviewDialogState();
}

class _ThreePoseReviewDialogState extends State<_ThreePoseReviewDialog> {
  late final TextEditingController _personIdController;
  late final TextEditingController _nameController;
  String? _personIdError;
  String? _nameError;

  @override
  void initState() {
    super.initState();
    _personIdController = TextEditingController(text: widget.initialPersonId);
    _nameController = TextEditingController(text: widget.initialName);
  }

  @override
  void dispose() {
    _personIdController.dispose();
    _nameController.dispose();
    super.dispose();
  }

  void _onSubmit() {
    final personId = _personIdController.text.trim();
    final name = _nameController.text.trim();
    if (personId.isEmpty) {
      setState(() => _personIdError = 'Please enter a person ID');
      return;
    }
    if (name.isEmpty) {
      setState(() => _nameError = 'Please enter a name');
      return;
    }
    Navigator.of(context).pop(
      _ReviewDialogResult(name: name, personId: personId),
    );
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
              controller: _personIdController,
              textCapitalization: TextCapitalization.characters,
              style: const TextStyle(color: AppColors.textLight),
              onChanged: (_) {
                if (_personIdError != null) {
                  setState(() => _personIdError = null);
                }
              },
              decoration: InputDecoration(
                labelText: 'Person ID (Roll / Emp ID)',
                hintText: 'Enter unique ID',
                errorText: _personIdError,
                labelStyle: const TextStyle(color: AppColors.textMuted),
                hintStyle: const TextStyle(color: Colors.white38),
                prefixIcon: const Icon(
                  Icons.badge_outlined,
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
            const SizedBox(height: 12),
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
