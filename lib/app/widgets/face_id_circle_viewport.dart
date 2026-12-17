import 'package:camera/camera.dart';
import 'package:face_recog_app/app/core/constants/app_colors.dart';
import 'package:flutter/material.dart';

class FaceIdCircleViewport extends StatefulWidget {
  final CameraController? cameraController;
  final bool isCameraInitialized;
  final String? errorMessage;
  final VoidCallback onRetryCamera;
  final bool isReady;
  final bool isScanning;
  final bool isComplete;
  final String statusBadgeText;

  const FaceIdCircleViewport({
    super.key,
    required this.cameraController,
    required this.isCameraInitialized,
    required this.errorMessage,
    required this.onRetryCamera,
    required this.isReady,
    required this.isScanning,
    required this.isComplete,
    required this.statusBadgeText,
  });

  @override
  State<FaceIdCircleViewport> createState() => _FaceIdCircleViewportState();
}

class _FaceIdCircleViewportState extends State<FaceIdCircleViewport>
    with SingleTickerProviderStateMixin {
  late final AnimationController _scanController;

  @override
  void initState() {
    super.initState();
    _scanController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _scanController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final double circleSize = (screenWidth * 0.74).clamp(230.0, 296.0);
    const greenColor = Color(0xFF22C55E);
    final activeGreen = widget.isReady || widget.isComplete;

    return Stack(
      alignment: Alignment.center,
      children: [
        AnimatedContainer(
          duration: const Duration(milliseconds: 240),
          width: circleSize + 14,
          height: circleSize + 14,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: SweepGradient(
              colors: activeGreen
                  ? const [
                      Color(0xFF16A34A),
                      Color(0xFF4ADE80),
                      Color(0xFF22C55E),
                      Color(0xFF16A34A),
                    ]
                  : const [
                      AppColors.primaryDark,
                      AppColors.primaryLight,
                      AppColors.primary,
                      AppColors.primaryDark,
                    ],
            ),
            boxShadow: [
              BoxShadow(
                color: (activeGreen ? greenColor : AppColors.primary).withValues(
                  alpha: (activeGreen || widget.isScanning) ? 0.34 : 0.16,
                ),
                blurRadius: (activeGreen || widget.isScanning) ? 26 : 14,
                spreadRadius: 2,
              ),
            ],
          ),
        ),
        Container(
          width: circleSize,
          height: circleSize,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: const Color(0xFF151921),
            border: Border.all(
              color: const Color(0xFF0D1015),
              width: 4,
            ),
          ),
          child: ClipOval(
            child: Stack(
              fit: StackFit.expand,
              children: [
                _buildCameraFeed(),
                IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(
                        colors: [
                          Colors.transparent,
                          Colors.black.withValues(alpha: 0.30),
                        ],
                        stops: const [0.72, 1.0],
                      ),
                    ),
                  ),
                ),
                if (widget.isScanning)
                  IgnorePointer(
                    child: AnimatedBuilder(
                      animation: _scanController,
                      builder: (_, _) {
                        return CustomPaint(
                          painter: _ScanlinePainter(
                            progress: _scanController.value,
                            color: activeGreen
                                ? greenColor
                                : AppColors.primaryLight,
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (!widget.isComplete)
          Positioned(
            top: 0,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 4),
              decoration: BoxDecoration(
                color: activeGreen
                    ? const Color(0xFF16A34A)
                    : const Color(0xFF1F2937),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.85),
                  width: 1.5,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    activeGreen
                        ? Icons.check_circle_rounded
                        : Icons.face_retouching_natural_rounded,
                    color: Colors.white,
                    size: 13,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    widget.statusBadgeText,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildCameraFeed() {
    if (widget.errorMessage != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.videocam_off_rounded,
                color: AppColors.error,
                size: 42,
              ),
              const SizedBox(height: 8),
              Text(
                widget.errorMessage!,
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
              const SizedBox(height: 10),
              ElevatedButton(
                onPressed: widget.onRetryCamera,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: Colors.white,
                ),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }

    if (!widget.isCameraInitialized || widget.cameraController == null) {
      return const Center(
        child: CircularProgressIndicator(color: AppColors.primary),
      );
    }

    final previewSize = widget.cameraController!.value.previewSize;
    return FittedBox(
      fit: BoxFit.cover,
      child: SizedBox(
        width: previewSize?.height ?? 1,
        height: previewSize?.width ?? 1,
        child: CameraPreview(widget.cameraController!),
      ),
    );
  }
}

class _ScanlinePainter extends CustomPainter {
  final double progress;
  final Color color;

  _ScanlinePainter({required this.progress, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final y = 24 + (size.height - 48) * progress;
    final rect = Rect.fromLTWH(16, y - 1.5, size.width - 32, 3);
    final paint = Paint()
      ..shader = LinearGradient(
        colors: [
          color.withValues(alpha: 0.0),
          color.withValues(alpha: 0.9),
          color.withValues(alpha: 0.0),
        ],
      ).createShader(rect);

    canvas.drawRect(rect, paint);
  }

  @override
  bool shouldRepaint(covariant _ScanlinePainter oldDelegate) {
    return oldDelegate.progress != progress || oldDelegate.color != color;
  }
}
