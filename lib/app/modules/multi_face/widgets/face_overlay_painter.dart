import 'dart:math' as math;

import 'package:face_recog_app/app/core/constants/app_colors.dart';
import 'package:face_recog_app/app/modules/multi_face/models/tracked_face.dart';
import 'package:flutter/material.dart';

/// Paints bounding boxes and non-overlapping identity labels for multiple tracked faces,
/// mapping upright ML Kit image coordinates onto a `BoxFit.cover` camera preview.
/// Repaints directly via [repaint] without requiring parent widget rebuilds.
class FaceOverlayPainter extends CustomPainter {
  final List<TrackedFace> Function() facesProvider;
  final Size Function() imageSizeProvider;
  final bool Function() isFrontCameraProvider;
  final bool Function() isScanningProvider;

  final Map<String, TextPainter> _textCache = {};

  FaceOverlayPainter({
    required Listenable repaint,
    required this.facesProvider,
    required this.imageSizeProvider,
    required this.isFrontCameraProvider,
    required this.isScanningProvider,
  }) : super(repaint: repaint);

  @override
  void paint(Canvas canvas, Size size) {
    if (!isScanningProvider()) return;
    final faces = facesProvider();
    final imageSize = imageSizeProvider();
    if (faces.isEmpty || imageSize.isEmpty || size.isEmpty) return;

    final isFrontCamera = isFrontCameraProvider();

    // Match BoxFit.cover scaling and centering used by the camera preview.
    final scaleX = size.width / imageSize.width;
    final scaleY = size.height / imageSize.height;
    final scale = math.max(scaleX, scaleY);
    final offsetX = (size.width - imageSize.width * scale) / 2.0;
    final offsetY = (size.height - imageSize.height * scale) / 2.0;

    final borderPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.6;
    final fillPaint = Paint()..style = PaintingStyle.fill;
    final bgPaint = Paint()..style = PaintingStyle.fill;

    final placedLabelRects = <Rect>[];

    for (final face in faces) {
      final mappedRect = _mapRect(
        face.boundingBox,
        scale: scale,
        offsetX: offsetX,
        offsetY: offsetY,
        widgetWidth: size.width,
        isFrontCamera: isFrontCamera,
      );

      final color = _colorForStatus(face.status);
      _drawFaceBox(canvas, mappedRect, color, borderPaint, fillPaint);
      _drawLabel(
        canvas,
        face: face,
        box: mappedRect,
        color: color,
        canvasSize: size,
        placedLabelRects: placedLabelRects,
        bgPaint: bgPaint,
      );
    }
  }

  Rect _mapRect(
    Rect rect, {
    required double scale,
    required double offsetX,
    required double offsetY,
    required double widgetWidth,
    required bool isFrontCamera,
  }) {
    final left = rect.left * scale + offsetX;
    final top = rect.top * scale + offsetY;
    final right = rect.right * scale + offsetX;
    final bottom = rect.bottom * scale + offsetY;

    if (isFrontCamera) {
      return Rect.fromLTRB(
        widgetWidth - right,
        top,
        widgetWidth - left,
        bottom,
      );
    }
    return Rect.fromLTRB(left, top, right, bottom);
  }

  Color _colorForStatus(FaceRecognitionStatus status) {
    switch (status) {
      case FaceRecognitionStatus.recognized:
        return AppColors.success;
      case FaceRecognitionStatus.notRegistered:
        return AppColors.error;
      case FaceRecognitionStatus.recognizing:
        return AppColors.multiFaceCard;
    }
  }

  void _drawFaceBox(
    Canvas canvas,
    Rect rect,
    Color color,
    Paint borderPaint,
    Paint fillPaint,
  ) {
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(12));
    borderPaint.color = color;
    canvas.drawRRect(rrect, borderPaint);

    fillPaint.color = color.withValues(alpha: 0.08);
    canvas.drawRRect(rrect, fillPaint);
  }

  void _drawLabel(
    Canvas canvas, {
    required TrackedFace face,
    required Rect box,
    required Color color,
    required Size canvasSize,
    required List<Rect> placedLabelRects,
    required Paint bgPaint,
  }) {
    final label = face.displayLabel;
    final maxLabelWidth = (canvasSize.width * 0.65).floorToDouble();
    final cacheKey = '$label|$maxLabelWidth';
    var textPainter = _textCache[cacheKey];
    if (textPainter == null) {
      if (_textCache.length > 64) {
        _textCache.clear();
      }
      textPainter = TextPainter(
        text: TextSpan(
          text: label,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 13,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.2,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout(maxWidth: maxLabelWidth);
      _textCache[cacheKey] = textPainter;
    }

    const padH = 10.0;
    const padV = 5.0;
    final pillW = textPainter.width + padH * 2;
    final pillH = textPainter.height + padV * 2;

    // Center horizontally above the face box, clamped inside the viewport.
    final rawLeft = box.center.dx - pillW / 2;
    final pillLeft = rawLeft
        .clamp(6.0, math.max(6.0, canvasSize.width - pillW - 6.0))
        .toDouble();

    // Prefer above the box; fall back below if too close to the top edge.
    double pillTop = box.top - pillH - 6.0;
    if (pillTop < 6.0) {
      pillTop = box.bottom + 6.0;
    }
    pillTop = pillTop
        .clamp(6.0, math.max(6.0, canvasSize.height - pillH - 6.0))
        .toDouble();

    Rect candidate = Rect.fromLTWH(pillLeft, pillTop, pillW, pillH);

    // Avoid overlapping previously placed labels by nudging vertically.
    for (int attempt = 0; attempt < 4; attempt++) {
      final overlaps = placedLabelRects.any((r) => r.overlaps(candidate));
      if (!overlaps) break;
      final shiftedTop = (candidate.top + pillH + 4.0)
          .clamp(6.0, math.max(6.0, canvasSize.height - pillH - 6.0))
          .toDouble();
      candidate = Rect.fromLTWH(pillLeft, shiftedTop, pillW, pillH);
    }

    placedLabelRects.add(candidate);

    bgPaint.color = color.withValues(alpha: 0.92);
    canvas.drawRRect(
      RRect.fromRectAndRadius(candidate, const Radius.circular(8)),
      bgPaint,
    );

    textPainter.paint(
      canvas,
      Offset(candidate.left + padH, candidate.top + padV),
    );
  }

  @override
  bool shouldRepaint(covariant FaceOverlayPainter oldDelegate) {
    return false;
  }
}
