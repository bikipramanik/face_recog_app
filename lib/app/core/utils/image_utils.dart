import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:camera/camera.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:image/image.dart' as img;

class ImageUtils {
  ImageUtils._();

  /// Converts a [CameraImage] from the camera stream into an ML Kit [InputImage].
  static InputImage? cameraImageToInputImage(
    CameraImage image,
    CameraDescription camera,
  ) {
    final rotation = InputImageRotationValue.fromRawValue(
      camera.sensorOrientation,
    );
    if (rotation == null) return null;

    final format = InputImageFormatValue.fromRawValue(image.format.raw);
    if (format == null) return null;

    if (Platform.isAndroid) {
      // Android camera plugin streams YUV_420_888; ML Kit expects NV21 bytes.
      final nv21Bytes = _yuv420ToNv21(image);
      return InputImage.fromBytes(
        bytes: nv21Bytes,
        metadata: InputImageMetadata(
          size: Size(image.width.toDouble(), image.height.toDouble()),
          rotation: rotation,
          format: InputImageFormat.nv21,
          bytesPerRow: image.width,
        ),
      );
    }

    if (image.planes.isEmpty) return null;
    final plane = image.planes.first;
    return InputImage.fromBytes(
      bytes: plane.bytes,
      metadata: InputImageMetadata(
        size: Size(image.width.toDouble(), image.height.toDouble()),
        rotation: rotation,
        format: format,
        bytesPerRow: plane.bytesPerRow,
      ),
    );
  }

  /// Converts a [CameraImage] into an upright [img.Image] matching ML Kit coordinates.
  static img.Image? cameraImageToImage(
    CameraImage image,
    CameraDescription camera,
  ) {
    img.Image? converted;
    if (image.format.group == ImageFormatGroup.yuv420) {
      converted = _convertYuv420ToImage(image);
    } else if (image.format.group == ImageFormatGroup.bgra8888) {
      converted = _convertBgra8888ToImage(image);
    } else if (image.format.group == ImageFormatGroup.nv21) {
      converted = _convertNv21ToImage(image);
    }
    if (converted == null) return null;

    final angle = camera.sensorOrientation;
    if (angle == 90) {
      return img.copyRotate(converted, angle: 90);
    } else if (angle == 180) {
      return img.copyRotate(converted, angle: 180);
    } else if (angle == 270) {
      return img.copyRotate(converted, angle: 270);
    }
    return converted;
  }

  /// Crops a face region from [source] using [boundingBox] with optional [marginRatio].
  static img.Image cropFace(
    img.Image source,
    Rect boundingBox, {
    double marginRatio = 0.0,
  }) {
    final marginX = boundingBox.width * marginRatio;
    final marginY = boundingBox.height * marginRatio;

    final left = (boundingBox.left - marginX).round().clamp(0, source.width - 1);
    final top = (boundingBox.top - marginY).round().clamp(0, source.height - 1);
    final right =
        (boundingBox.right + marginX).round().clamp(left + 1, source.width);
    final bottom =
        (boundingBox.bottom + marginY).round().clamp(top + 1, source.height);

    return img.copyCrop(
      source,
      x: left,
      y: top,
      width: right - left,
      height: bottom - top,
    );
  }

  /// Builds a `[1, height, width, 3]` float32 tensor normalized by `(c - mean) / std`.
  static List<List<List<List<double>>>> imageToFloatTensor(
    img.Image image, {
    required int width,
    required int height,
    double mean = 128.0,
    double std = 128.0,
  }) {
    final resized = img.copyResize(image, width: width, height: height);
    return [
      List.generate(height, (y) {
        return List.generate(width, (x) {
          final pixel = resized.getPixel(x, y);
          return [
            (pixel.r - mean) / std,
            (pixel.g - mean) / std,
            (pixel.b - mean) / std,
          ];
        });
      }),
    ];
  }

  static Uint8List _yuv420ToNv21(CameraImage image) {
    final width = image.width;
    final height = image.height;
    final yPlane = image.planes[0];
    final uPlane = image.planes[1];
    final vPlane = image.planes[2];

    final nv21 = Uint8List(width * height + (width * height ~/ 2));
    int offset = 0;

    for (int row = 0; row < height; row++) {
      final rowStart = row * yPlane.bytesPerRow;
      nv21.setRange(offset, offset + width, yPlane.bytes, rowStart);
      offset += width;
    }

    final uvHeight = height ~/ 2;
    final uvWidth = width ~/ 2;
    final uPixelStride = uPlane.bytesPerPixel ?? 1;
    final vPixelStride = vPlane.bytesPerPixel ?? 1;

    for (int row = 0; row < uvHeight; row++) {
      final uRowStart = row * uPlane.bytesPerRow;
      final vRowStart = row * vPlane.bytesPerRow;
      for (int col = 0; col < uvWidth; col++) {
        nv21[offset++] = vPlane.bytes[vRowStart + col * vPixelStride];
        nv21[offset++] = uPlane.bytes[uRowStart + col * uPixelStride];
      }
    }
    return nv21;
  }

  static img.Image _convertYuv420ToImage(CameraImage image) {
    final width = image.width;
    final height = image.height;
    final yPlane = image.planes[0];
    final uPlane = image.planes[1];
    final vPlane = image.planes[2];

    final uPixelStride = uPlane.bytesPerPixel ?? 1;
    final vPixelStride = vPlane.bytesPerPixel ?? 1;
    final out = img.Image(width: width, height: height);

    for (int y = 0; y < height; y++) {
      final yRow = y * yPlane.bytesPerRow;
      final uvRow = (y >> 1) * uPlane.bytesPerRow;
      final vvRow = (y >> 1) * vPlane.bytesPerRow;
      for (int x = 0; x < width; x++) {
        final uvCol = x >> 1;
        final yp = yPlane.bytes[yRow + x];
        final up = uPlane.bytes[uvRow + uvCol * uPixelStride];
        final vp = vPlane.bytes[vvRow + uvCol * vPixelStride];

        final r = (yp + 1.402 * (vp - 128)).round().clamp(0, 255);
        final g =
            (yp - 0.344136 * (up - 128) - 0.714136 * (vp - 128))
                .round()
                .clamp(0, 255);
        final b = (yp + 1.772 * (up - 128)).round().clamp(0, 255);
        out.setPixelRgb(x, y, r, g, b);
      }
    }
    return out;
  }

  static img.Image _convertNv21ToImage(CameraImage image) {
    final width = image.width;
    final height = image.height;
    final bytes = image.planes[0].bytes;
    final frameSize = width * height;
    final out = img.Image(width: width, height: height);

    for (int y = 0; y < height; y++) {
      for (int x = 0; x < width; x++) {
        final yp = bytes[y * width + x];
        final uvIndex = frameSize + (y >> 1) * width + (x & ~1);
        final vp = bytes[uvIndex];
        final up = bytes[uvIndex + 1];

        final r = (yp + 1.402 * (vp - 128)).round().clamp(0, 255);
        final g =
            (yp - 0.344136 * (up - 128) - 0.714136 * (vp - 128))
                .round()
                .clamp(0, 255);
        final b = (yp + 1.772 * (up - 128)).round().clamp(0, 255);
        out.setPixelRgb(x, y, r, g, b);
      }
    }
    return out;
  }

  static img.Image _convertBgra8888ToImage(CameraImage image) {
    final plane = image.planes[0];
    return img.Image.fromBytes(
      width: image.width,
      height: image.height,
      bytes: plane.bytes.buffer,
      order: img.ChannelOrder.bgra,
      rowStride: plane.bytesPerRow,
    );
  }
}
