import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui';

import 'package:camera/camera.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:image/image.dart' as img;

class PreparedFaceData {
  final int imageWidth;
  final int imageHeight;
  final double brightness;
  final int sharpness;
  final Float32List recognitionInput;
  final Float32List antiSpoofInput;

  const PreparedFaceData({
    required this.imageWidth,
    required this.imageHeight,
    required this.brightness,
    required this.sharpness,
    required this.recognitionInput,
    required this.antiSpoofInput,
  });
}

class ImageUtils {
  ImageUtils._();

  /// Returns the upright image dimensions matching ML Kit's rotated coordinates.
  static Size uprightImageSize(CameraImage image, CameraDescription camera) {
    final angle = camera.sensorOrientation;
    if (angle == 90 || angle == 270) {
      return Size(image.height.toDouble(), image.width.toDouble());
    }
    return Size(image.width.toDouble(), image.height.toDouble());
  }

  /// Converts a [CameraImage] from the camera stream into an ML Kit [InputImage].
  static InputImage? cameraImageToInputImage(
    CameraImage image,
    CameraDescription camera,
  ) {
    final rotation = InputImageRotationValue.fromRawValue(
      camera.sensorOrientation,
    );
    if (rotation == null) return null;

    if (Platform.isAndroid) {
      // If the camera already streams NV21 (single plane), pass it directly;
      // otherwise convert YUV_420_888 (3 planes) to NV21.
      final Uint8List nv21Bytes;
      if (image.format.group == ImageFormatGroup.nv21 &&
          image.planes.length == 1) {
        nv21Bytes = image.planes.first.bytes;
      } else if (image.planes.length >= 3) {
        nv21Bytes = _yuv420ToNv21(image);
      } else {
        return null;
      }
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

    final format = InputImageFormatValue.fromRawValue(image.format.raw);
    if (format == null || image.planes.isEmpty) return null;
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

  static const double minMeanLuminance = 45.0;
  static const double maxMeanLuminance = 240.0;
  static const int minLaplacianSharpness = 40;

  /// Fast mean luma estimate [0..255] from a YUV/NV21 camera frame's Y-plane.
  /// Returns `null` if the frame format has no Y-plane (e.g. BGRA).
  static double? estimateStreamBrightness(CameraImage image) {
    if (image.planes.isEmpty) return null;
    if (image.format.group == ImageFormatGroup.bgra8888) return null;
    final yBytes = image.planes.first.bytes;
    if (yBytes.isEmpty) return null;

    int sum = 0;
    int count = 0;
    for (int i = 0; i < yBytes.length; i += 16) {
      sum += yBytes[i];
      count++;
    }
    return count == 0 ? null : sum / count;
  }

  /// Estimates mean luminance [0..255] of an RGB [img.Image] crop.
  static double estimateImageBrightness(img.Image image) {
    double sum = 0.0;
    int count = 0;
    for (int y = 0; y < image.height; y += 4) {
      for (int x = 0; x < image.width; x += 4) {
        final p = image.getPixel(x, y);
        sum += 0.299 * p.r + 0.587 * p.g + 0.114 * p.b;
        count++;
      }
    }
    return count == 0 ? 0.0 : sum / count;
  }

  /// Estimates sharpness using a 3x3 Laplacian filter on a 256x256 grayscale crop.
  static int laplacianSharpness(img.Image source) {
    final resized = img.copyResize(
      source,
      width: 256,
      height: 256,
      interpolation: img.Interpolation.linear,
    );
    final gray = img.grayscale(resized);
    const laplace = [
      [0, 1, 0],
      [1, -4, 1],
      [0, 1, 0],
    ];

    int count = 0;
    for (int y = 1; y < 255; y += 2) {
      for (int x = 1; x < 255; x += 2) {
        int sum = 0;
        for (int ky = -1; ky <= 1; ky++) {
          for (int kx = -1; kx <= 1; kx++) {
            final lum = gray.getPixel(x + kx, y + ky).r.toInt();
            sum += lum * laplace[ky + 1][kx + 1];
          }
        }
        if (sum.abs() > 50) {
          count++;
        }
      }
    }
    return count;
  }

  /// Crops a square face region from [source] centered on [boundingBox] with [marginRatio].
  /// Using a square crop avoids aspect-ratio distortion when resizing to 112x112 or 256x256.
  static img.Image cropSquareFace(
    img.Image source,
    Rect boundingBox, {
    double marginRatio = 0.0,
  }) {
    final maxSide = boundingBox.width > boundingBox.height
        ? boundingBox.width
        : boundingBox.height;
    final halfSide = (maxSide * (1.0 + 2.0 * marginRatio)) / 2.0;
    final cx = boundingBox.center.dx;
    final cy = boundingBox.center.dy;

    final left = (cx - halfSide).round().clamp(0, source.width - 1);
    final top = (cy - halfSide).round().clamp(0, source.height - 1);
    final right = (cx + halfSide).round().clamp(left + 1, source.width);
    final bottom = (cy + halfSide).round().clamp(top + 1, source.height);

    return img.copyCrop(
      source,
      x: left,
      y: top,
      width: right - left,
      height: bottom - top,
    );
  }

  /// Shared preprocessing pipeline for BOTH registration and verification.
  /// Runs file read, JPEG decode, EXIF bake, square cropping, quality metrics,
  /// and flat Float32 tensor packing inside a background isolate.
  static Future<PreparedFaceData?> prepareFaceFromFile({
    required String imagePath,
    required Rect faceBox,
    int recognitionWidth = 112,
    int recognitionHeight = 112,
    double recognitionMean = 128.0,
    double recognitionStd = 128.0,
    int antiSpoofWidth = 256,
    int antiSpoofHeight = 256,
    double antiSpoofMean = 0.0,
    double antiSpoofStd = 255.0,
  }) {
    final left = faceBox.left;
    final top = faceBox.top;
    final right = faceBox.right;
    final bottom = faceBox.bottom;

    return Isolate.run(() {
      final bytes = File(imagePath).readAsBytesSync();
      final decoded = img.decodeImage(bytes);
      if (decoded == null) return null;

      final oriented = img.bakeOrientation(decoded);
      final box = Rect.fromLTRB(left, top, right, bottom);

      // 1. Square crop with small margin for MobileFaceNet (avoids aspect distortion).
      final recogCrop = cropSquareFace(oriented, box, marginRatio: 0.08);
      // 2. Tight face crop for FaceAntiSpoofing.tflite (matches its expected training crop).
      final spoofCrop = cropFace(oriented, box, marginRatio: 0.0);

      final brightness = estimateImageBrightness(recogCrop);
      final sharpness = laplacianSharpness(recogCrop);

      final recogTensor = imageToFloat32Buffer(
        recogCrop,
        width: recognitionWidth,
        height: recognitionHeight,
        mean: recognitionMean,
        std: recognitionStd,
      );
      final spoofTensor = imageToFloat32Buffer(
        spoofCrop,
        width: antiSpoofWidth,
        height: antiSpoofHeight,
        mean: antiSpoofMean,
        std: antiSpoofStd,
      );

      return PreparedFaceData(
        imageWidth: oriented.width,
        imageHeight: oriented.height,
        brightness: brightness,
        sharpness: sharpness,
        recognitionInput: recogTensor,
        antiSpoofInput: spoofTensor,
      );
    });
  }

  /// Packs an [img.Image] into a flat `[1, height, width, 3]` Float32List in RGB order
  /// normalized by `(channel - mean) / std`.
  static Float32List imageToFloat32Buffer(
    img.Image image, {
    required int width,
    required int height,
    double mean = 128.0,
    double std = 128.0,
  }) {
    final resized = img.copyResize(
      image,
      width: width,
      height: height,
      interpolation: img.Interpolation.linear,
    );
    final buffer = Float32List(height * width * 3);
    int idx = 0;
    for (int y = 0; y < height; y++) {
      for (int x = 0; x < width; x++) {
        final pixel = resized.getPixel(x, y);
        buffer[idx++] = (pixel.r - mean) / std;
        buffer[idx++] = (pixel.g - mean) / std;
        buffer[idx++] = (pixel.b - mean) / std;
      }
    }
    return buffer;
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
