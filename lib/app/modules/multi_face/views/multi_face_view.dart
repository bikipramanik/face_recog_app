import 'package:camera/camera.dart';
import 'package:face_recog_app/app/core/constants/app_colors.dart';
import 'package:face_recog_app/app/modules/multi_face/controllers/multi_face_controller.dart';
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
          child: Obx(() {
            final initialized = controller.isCameraInitialized.value;
            final error = controller.errorMessage.value;
            final scanning = controller.isScanning.value;
            final count = controller.registeredCount.value;

            return Column(
              children: [
                _buildTopHud(count),
                const SizedBox(height: 12),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: _buildCameraViewport(
                      initialized: initialized,
                      error: error,
                      scanning: scanning,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                _buildBottomDock(initialized: initialized, scanning: scanning),
              ],
            );
          }),
        ),
      ),
    );
  }

  Widget _buildTopHud(int registeredCount) {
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
                Text(
                  registeredCount > 0
                      ? '$registeredCount registered profile(s)'
                      : 'No registered profiles yet',
                  style: const TextStyle(
                    fontSize: 12,
                    color: Colors.white70,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          _buildGlassIconBtn(
            icon: Icons.cameraswitch_rounded,
            tooltip: 'Switch Camera',
            onTap: controller.switchCamera,
          ),
        ],
      ),
    );
  }

  Widget _buildCameraViewport({
    required bool initialized,
    required String? error,
    required bool scanning,
  }) {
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
            if (initialized && error == null) ...[
              _buildCornerGuides(scanning),
              Positioned(
                top: 14,
                left: 0,
                right: 0,
                child: Center(
                  child: _buildStatusBadge(scanning),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildCameraPreview(CameraController camController) {
    final previewSize = camController.value.previewSize;
    if (previewSize == null) {
      return CameraPreview(camController);
    }

    return FittedBox(
      fit: BoxFit.cover,
      child: SizedBox(
        width: previewSize.height,
        height: previewSize.width,
        child: CameraPreview(camController),
      ),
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

  Widget _buildStatusBadge(bool scanning) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.58),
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
            scanning ? 'Scanning Multiple Faces...' : 'Camera Ready',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCornerGuides(bool scanning) {
    final color = scanning
        ? AppColors.multiFaceCard
        : Colors.white.withValues(alpha: 0.45);
    return IgnorePointer(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: CustomPaint(
          painter: _FrameCornersPainter(color: color),
        ),
      ),
    );
  }

  Widget _buildBottomDock({
    required bool initialized,
    required bool scanning,
  }) {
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
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      scanning
                          ? 'Multi-face detection active'
                          : 'Position multiple faces in frame',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      scanning
                          ? 'Tap Stop when finished'
                          : 'Tap Start Recognition to begin scanning',
                      style: const TextStyle(
                        color: Colors.white60,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            height: 50,
            child: ElevatedButton.icon(
              onPressed: initialized ? controller.toggleScanning : null,
              icon: Icon(
                scanning ? Icons.stop_rounded : Icons.play_arrow_rounded,
              ),
              label: Text(
                scanning ? 'Stop Recognition' : 'Start Recognition',
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor:
                    scanning ? AppColors.error : AppColors.multiFaceCard,
                foregroundColor: Colors.white,
                disabledBackgroundColor: Colors.white12,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ),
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

class _FrameCornersPainter extends CustomPainter {
  final Color color;

  const _FrameCornersPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    const cornerLen = 26.0;
    const radius = 12.0;
    final paint = Paint()
      ..color = color
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    // Top-left
    canvas.drawPath(
      Path()
        ..moveTo(0, cornerLen)
        ..lineTo(0, radius)
        ..quadraticBezierTo(0, 0, radius, 0)
        ..lineTo(cornerLen, 0),
      paint,
    );

    // Top-right
    canvas.drawPath(
      Path()
        ..moveTo(size.width - cornerLen, 0)
        ..lineTo(size.width - radius, 0)
        ..quadraticBezierTo(size.width, 0, size.width, radius)
        ..lineTo(size.width, cornerLen),
      paint,
    );

    // Bottom-left
    canvas.drawPath(
      Path()
        ..moveTo(0, size.height - cornerLen)
        ..lineTo(0, size.height - radius)
        ..quadraticBezierTo(0, size.height, radius, size.height)
        ..lineTo(cornerLen, size.height),
      paint,
    );

    // Bottom-right
    canvas.drawPath(
      Path()
        ..moveTo(size.width - cornerLen, size.height)
        ..lineTo(size.width - radius, size.height)
        ..quadraticBezierTo(
          size.width,
          size.height,
          size.width,
          size.height - radius,
        )
        ..lineTo(size.width, size.height - cornerLen),
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant _FrameCornersPainter oldDelegate) {
    return oldDelegate.color != color;
  }
}
