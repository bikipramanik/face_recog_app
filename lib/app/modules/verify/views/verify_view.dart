import 'package:face_recog_app/app/core/constants/app_colors.dart';
import 'package:face_recog_app/app/modules/verify/controllers/verify_controller.dart';
import 'package:face_recog_app/app/widgets/face_id_circle_viewport.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

class VerifyView extends GetView<VerifyController> {
  const VerifyView({super.key});

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: const Color(0xFF0D1015),
        body: SafeArea(
          child: Obx(() {
            final stage = controller.stage.value;
            final result = controller.verifyResult.value;
            final hasRegistered = controller.registeredFaces.isNotEmpty;
            final isScanning = stage == VerifyStage.aligning ||
                stage == VerifyStage.livenessChallenge ||
                stage == VerifyStage.antiSpoofAndMatch;
            final isReady = stage == VerifyStage.livenessChallenge ||
                stage == VerifyStage.antiSpoofAndMatch;

            return Stack(
              children: [
                Column(
                  children: [
                    _buildTopHud(hasRegistered),
                    const SizedBox(height: 12),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          FaceIdCircleViewport(
                            cameraController: controller.cameraController,
                            isCameraInitialized:
                                controller.isCameraInitialized.value,
                            errorMessage: controller.errorMessage.value,
                            onRetryCamera: controller.initCameras,
                            isReady: isReady,
                            isScanning: isScanning,
                            isComplete: result?.isSuccess == true,
                            statusBadgeText: _badgeText(stage),
                          ),
                          const SizedBox(height: 16),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 20),
                            child: _buildStatusCard(stage),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    _buildBottomControlDock(stage, hasRegistered),
                  ],
                ),
                if (result != null) _buildResultOverlay(result),
              ],
            );
          }),
        ),
      ),
    );
  }

  String _badgeText(VerifyStage stage) {
    switch (stage) {
      case VerifyStage.idle:
        return 'Ready to Verify';
      case VerifyStage.aligning:
        return 'Aligning Face';
      case VerifyStage.livenessChallenge:
        return 'Liveness Check';
      case VerifyStage.antiSpoofAndMatch:
        return 'Matching...';
      case VerifyStage.completed:
        return 'Completed';
    }
  }

  String _stageTitle(VerifyStage stage) {
    switch (stage) {
      case VerifyStage.idle:
        return 'Face Verification';
      case VerifyStage.aligning:
        return 'Step 1: Align Your Face';
      case VerifyStage.livenessChallenge:
        return 'Step 2: Active Liveness';
      case VerifyStage.antiSpoofAndMatch:
        return 'Step 3: Anti-Spoof & Match';
      case VerifyStage.completed:
        return 'Verification Complete';
    }
  }

  IconData _stageIcon(VerifyStage stage) {
    switch (stage) {
      case VerifyStage.idle:
        return Icons.verified_user_outlined;
      case VerifyStage.aligning:
        return Icons.center_focus_strong_rounded;
      case VerifyStage.livenessChallenge:
        return Icons.visibility_rounded;
      case VerifyStage.antiSpoofAndMatch:
        return Icons.shield_outlined;
      case VerifyStage.completed:
        return Icons.check_rounded;
    }
  }

  Widget _buildTopHud(bool hasRegistered) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Row(
        children: [
          _buildGlassIconBtn(
            icon: Icons.close_rounded,
            tooltip: 'Close Camera',
            onTap: () => Get.back(),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Verify Face',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  hasRegistered
                      ? '${controller.registeredFaces.length} registered profile(s)'
                      : 'No registered faces',
                  style: const TextStyle(
                    fontSize: 12,
                    color: Colors.white70,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          if (controller.isCameraInitialized.value)
            _buildGlassIconBtn(
              icon: Icons.cameraswitch_rounded,
              tooltip: 'Switch Camera',
              onTap: controller.switchCamera,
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

  Widget _buildStatusCard(VerifyStage stage) {
    final isActive = stage == VerifyStage.livenessChallenge ||
        stage == VerifyStage.antiSpoofAndMatch;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xFF171B22),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isActive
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
              color: isActive
                  ? const Color(0xFF16A34A)
                  : AppColors.primaryDark,
              shape: BoxShape.circle,
            ),
            child: Icon(_stageIcon(stage), color: Colors.white, size: 18),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _stageTitle(stage),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  controller.statusText.value,
                  style: TextStyle(
                    color: isActive
                        ? const Color(0xFF4ADE80)
                        : Colors.white.withValues(alpha: 0.75),
                    fontSize: 12,
                    fontWeight: isActive ? FontWeight.w600 : FontWeight.normal,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBottomControlDock(VerifyStage stage, bool hasRegistered) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 14),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      decoration: BoxDecoration(
        color: const Color(0xFF171B22),
        borderRadius: BorderRadius.circular(26),
        border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
      ),
      child: SizedBox(
        width: double.infinity,
        height: 50,
        child: !hasRegistered
            ? ElevatedButton.icon(
                onPressed: () => Get.back(),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18),
                  ),
                ),
                icon: const Icon(Icons.person_add_alt_1_rounded),
                label: const Text(
                  'Register a Face First',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                ),
              )
            : stage == VerifyStage.idle
                ? ElevatedButton.icon(
                    onPressed: controller.startVerification,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                    ),
                    icon: const Icon(Icons.face_retouching_natural_rounded),
                    label: const Text(
                      'Start Verification',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  )
                : ElevatedButton.icon(
                    onPressed: controller.resetVerification,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.white.withValues(alpha: 0.10),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                    ),
                    icon: const Icon(Icons.close_rounded),
                    label: const Text(
                      'Cancel',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
      ),
    );
  }

  Widget _buildResultOverlay(VerifyResult result) {
    return Container(
      color: Colors.black54,
      child: Center(
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 28),
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                result.isSuccess
                    ? Icons.verified_rounded
                    : Icons.gpp_bad_rounded,
                color: result.isSuccess ? AppColors.success : AppColors.error,
                size: 56,
              ),
              const SizedBox(height: 12),
              Text(
                result.title,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: AppColors.textLight,
                  fontSize: 19,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                result.message,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: AppColors.textMuted,
                  fontSize: 14,
                ),
              ),
              if (result.similarity != null) ...[
                const SizedBox(height: 8),
                Text(
                  'Match score: ${(result.similarity!.clamp(0.0, 1.0) * 100).toStringAsFixed(1)}%',
                  style: const TextStyle(
                    color: AppColors.primaryLight,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              const SizedBox(height: 20),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: controller.resetVerification,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.textLight,
                        side: const BorderSide(color: Colors.white24),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: const Text('Try Again'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () => Get.back(),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: const Text('Done'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
