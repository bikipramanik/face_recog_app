import 'package:camera/camera.dart';
import 'package:face_recog_app/app/core/constants/app_colors.dart';
import 'package:face_recog_app/app/modules/multi_face/controllers/multi_face_controller.dart';
import 'package:face_recog_app/app/modules/multi_face/models/tracked_face.dart';
import 'package:face_recog_app/app/modules/multi_face/widgets/face_overlay_painter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

class MultiFaceView extends GetView<MultiFaceController> {
  const MultiFaceView({super.key});

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: const Color(0xFF0D1015),
        body: SafeArea(
          child: Column(
            children: [
              _buildTopHud(context),
              const SizedBox(height: 12),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: _buildCameraViewport(),
                ),
              ),
              const SizedBox(height: 12),
              _buildBottomDock(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTopHud(BuildContext context) {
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
                  'Multi-Face Recognition',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 2),
                Obx(() {
                  final count = controller.registeredCount.value;
                  return Text(
                    count > 0
                        ? '$count registered profile(s)'
                        : 'No registered profiles yet',
                    style: const TextStyle(
                      fontSize: 12,
                      color: Colors.white70,
                      fontWeight: FontWeight.w500,
                    ),
                  );
                }),
              ],
            ),
          ),
          Obx(() {
            if (!controller.canZoom2x.value) return const SizedBox.shrink();
            final zoomed = controller.isZoomed2x.value;
            return Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Tooltip(
                message: zoomed ? 'Reset Zoom (1x)' : 'Zoom 2x for distant faces',
                child: InkWell(
                  onTap: controller.toggleZoom,
                  borderRadius: BorderRadius.circular(14),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: zoomed
                          ? AppColors.multiFaceCard.withValues(alpha: 0.85)
                          : Colors.white.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: zoomed
                            ? AppColors.multiFaceCard
                            : Colors.white.withValues(alpha: 0.14),
                      ),
                    ),
                    child: Text(
                      zoomed ? '2x' : '1x',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
            );
          }),
          if (kDebugMode) ...[
            _buildGlassIconBtn(
              icon: Icons.bug_report_outlined,
              tooltip: 'Run Pipeline Gap Diagnostic',
              onTap: () => _handleGapDiagnostic(context),
            ),
            const SizedBox(width: 8),
          ],
          Obx(() {
            final running = controller.isBenchmarking.value;
            return _buildGlassIconBtn(
              icon: running
                  ? Icons.hourglass_top_rounded
                  : Icons.speed_rounded,
              tooltip: 'Run Device Benchmark',
              onTap: running ? () {} : () => _handleBenchmark(context),
            );
          }),
          const SizedBox(width: 8),
          _buildGlassIconBtn(
            icon: Icons.cameraswitch_rounded,
            tooltip: 'Switch Camera',
            onTap: controller.switchCamera,
          ),
        ],
      ),
    );
  }

  Future<void> _handleGapDiagnostic(BuildContext context) async {
    final result = await controller.runPipelineGapDiagnostic();
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text(
          'Pipeline Gap Diagnostic',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
        content: SelectableText(
          result,
          style: const TextStyle(
            color: Colors.white70,
            fontFamily: 'monospace',
            fontSize: 12.5,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _handleBenchmark(BuildContext context) async {
    final report = await controller.runBenchmark();
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text(
          'Device Benchmark Report',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SingleChildScrollView(
              child: SelectableText(
                report,
                style: const TextStyle(
                  color: Colors.white70,
                  fontFamily: 'monospace',
                  fontSize: 11.5,
                ),
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Widget _buildCameraViewport() {
    return Obx(() {
      final initialized = controller.isCameraInitialized.value;
      final error = controller.errorMessage.value;
      final scanning = controller.isScanning.value;

      return Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(
            color: scanning
                ? AppColors.multiFaceCard.withValues(alpha: 0.85)
                : Colors.white.withValues(alpha: 0.14),
            width: scanning ? 2 : 1.2,
          ),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(23),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (error != null)
                _buildErrorState(error)
              else if (!initialized || controller.cameraController == null)
                _buildLoadingState()
              else
                _buildCameraPreview(controller.cameraController!),
              if (initialized && error == null)
                RepaintBoundary(
                  child: CustomPaint(
                    painter: FaceOverlayPainter(
                      repaint: controller.overlayRepaint,
                      facesProvider: () => controller.trackedFaces,
                      imageSizeProvider: () => controller.uprightImageSize,
                      isFrontCameraProvider: () =>
                          controller.isFrontCamera.value,
                      isScanningProvider: () => controller.isScanning.value,
                    ),
                  ),
                ),
              if (initialized && error == null)
                Positioned(
                  top: 14,
                  left: 0,
                  right: 0,
                  child: Center(child: _buildStatusBadge()),
                ),
            ],
          ),
        ),
      );
    });
  }

  Widget _buildCameraPreview(CameraController camController) {
    final previewSize = camController.value.previewSize;
    if (previewSize == null) {
      return CameraPreview(camController);
    }

    return LayoutBuilder(
      builder: (context, _) {
        final isPortrait =
            MediaQuery.orientationOf(context) == Orientation.portrait;
        final w = isPortrait ? previewSize.height : previewSize.width;
        final h = isPortrait ? previewSize.width : previewSize.height;
        return FittedBox(
          fit: BoxFit.cover,
          child: SizedBox(
            width: w,
            height: h,
            child: CameraPreview(camController),
          ),
        );
      },
    );
  }

  Widget _buildLoadingState() {
    return const Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        CircularProgressIndicator(color: AppColors.multiFaceCard),
        SizedBox(height: 14),
        Text(
          'Opening camera...',
          style: TextStyle(color: Colors.white70, fontSize: 14),
        ),
      ],
    );
  }

  Widget _buildErrorState(String error) {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(
            Icons.videocam_off_rounded,
            size: 48,
            color: AppColors.error,
          ),
          const SizedBox(height: 12),
          Text(
            error,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white70, fontSize: 14),
          ),
          const SizedBox(height: 16),
          ElevatedButton.icon(
            onPressed: controller.initCameras,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('Retry'),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.multiFaceCard,
              foregroundColor: Colors.white,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusBadge() {
    return Obx(() {
      final scanning = controller.isScanning.value;
      final text = controller.statusBadgeText.value;

      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.62),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: scanning
                ? AppColors.multiFaceCard.withValues(alpha: 0.7)
                : Colors.white24,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: scanning ? AppColors.multiFaceCard : Colors.white54,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              text,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      );
    });
  }

  Widget _buildBottomDock() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
      decoration: BoxDecoration(
        color: AppColors.surface.withValues(alpha: 0.92),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(
          top: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Obx(() {
            final chips = controller.chipSummaries;
            if (chips.isEmpty) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: AppColors.multiFaceCard.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Icon(
                          Icons.groups_rounded,
                          color: AppColors.multiFaceCard,
                          size: 22,
                        ),
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Position faces inside the frame',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 14.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            SizedBox(height: 2),
                            Text(
                              'Faces are detected and recognized automatically on-device',
                              style: TextStyle(
                                color: Colors.white60,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                ],
              );
            }

            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  height: 34,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: chips.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (_, index) {
                      final f = chips[index];
                      final chipColor =
                          f.status == FaceRecognitionStatus.recognized
                              ? AppColors.success
                              : f.status == FaceRecognitionStatus.notRegistered
                                  ? AppColors.error
                                  : AppColors.multiFaceCard;
                      return Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: chipColor.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: chipColor.withValues(alpha: 0.7),
                          ),
                        ),
                        child: Text(
                          f.label,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 12),
              ],
            );
          }),
          Obx(() {
            final initialized = controller.isCameraInitialized.value;
            final scanning = controller.isScanning.value;
            return SizedBox(
              width: double.infinity,
              height: 48,
              child: ElevatedButton.icon(
                onPressed: initialized ? controller.toggleScanning : null,
                icon: Icon(
                  scanning ? Icons.pause_rounded : Icons.play_arrow_rounded,
                ),
                label: Text(
                  scanning ? 'Pause Recognition' : 'Resume Recognition',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor:
                      scanning ? Colors.white12 : AppColors.multiFaceCard,
                  foregroundColor: Colors.white,
                  disabledBackgroundColor: Colors.white12,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildGlassIconBtn({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
          ),
          child: Icon(icon, color: Colors.white, size: 22),
        ),
      ),
    );
  }
}
