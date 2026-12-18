import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui';

import 'package:camera/camera.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:image/image.dart' as img;

class RawCameraFrameSnapshot {
  final int width;
  final int height;
  final ImageFormatGroup formatGroup;
  final int sensorOrientation;
  final List<Uint8List> planeBytes;
  final List<int> planeRowStrides;
  final List<int?> planePixelStrides;

  const RawCameraFrameSnapshot({
    required this.width,
    required this.height,
    required this.formatGroup,
    required this.sensorOrientation,
    required this.planeBytes,
    required this.planeRowStrides,
    required this.planePixelStrides,
  });

  factory RawCameraFrameSnapshot.fromCameraImage(
    CameraImage image,
    CameraDescription camera,
  ) {
    return RawCameraFrameSnapshot(
      width: image.width,
      height: image.height,
      formatGroup: image.format.group,
      sensorOrientation: camera.sensorOrientation,
      planeBytes: image.planes.map((p) => Uint8List.fromList(p.bytes)).toList(),
      planeRowStrides: image.planes.map((p) => p.bytesPerRow).toList(),
      planePixelStrides: image.planes.map((p) => p.bytesPerPixel).toList(),
    );
  }
}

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
    final planeBytes = image.planes.map((p) => p.bytes).toList();
    final planeRowStrides = image.planes.map((p) => p.bytesPerRow).toList();
    final planePixelStrides = image.planes.map((p) => p.bytesPerPixel).toList();
    return _rawPlanesToUprightImage(
      width: image.width,
      height: image.height,
      formatGroup: image.format.group,
      sensorOrientation: camera.sensorOrientation,
      planeBytes: planeBytes,
      planeRowStrides: planeRowStrides,
      planePixelStrides: planePixelStrides,
    );
  }

  /// Prepares `[1, H, W, 3]` Float32 tensors for multiple faces from a single [CameraImage]
  /// in a background isolate, decoding and rotating the frame only once per batch.
  static Future<Map<int, Float32List>> prepareMultipleFacesFromCameraImage({
    required CameraImage image,
    required CameraDescription camera,
    required Map<int, Rect> faceBoxes,
    int recognitionWidth = 112,
    int recognitionHeight = 112,
    double recognitionMean = 128.0,
    double recognitionStd = 128.0,
  }) {
    if (faceBoxes.isEmpty) return Future.value({});

    final width = image.width;
    final height = image.height;
    final formatGroup = image.format.group;
    final sensorOrientation = camera.sensorOrientation;
    final planeBytes =
        image.planes.map((p) => Uint8List.fromList(p.bytes)).toList();
    final planeRowStrides = image.planes.map((p) => p.bytesPerRow).toList();
    final planePixelStrides = image.planes.map((p) => p.bytesPerPixel).toList();
    final serializedBoxes = faceBoxes.map(
      (id, rect) => MapEntry(id, [rect.left, rect.top, rect.right, rect.bottom]),
    );

    return Isolate.run(() {
      final oriented = _rawPlanesToUprightImage(
        width: width,
        height: height,
        formatGroup: formatGroup,
        sensorOrientation: sensorOrientation,
        planeBytes: planeBytes,
        planeRowStrides: planeRowStrides,
        planePixelStrides: planePixelStrides,
      );
      if (oriented == null) return <int, Float32List>{};

      final result = <int, Float32List>{};
      for (final entry in serializedBoxes.entries) {
        final coords = entry.value;
        final box = Rect.fromLTRB(coords[0], coords[1], coords[2], coords[3]);
        final crop = cropSquareFace(oriented, box, marginRatio: 0.08);
        result[entry.key] = imageToFloat32Buffer(
          crop,
          width: recognitionWidth,
          height: recognitionHeight,
          mean: recognitionMean,
          std: recognitionStd,
        );
      }
      return result;
    });
  }

  /// Computes the clamped square crop coordinates `[left, top, right, bottom]`
  /// in upright image space matching [cropSquareFace].
  static List<int> computeSquareCropBounds({
    required double boxLeft,
    required double boxTop,
    required double boxRight,
    required double boxBottom,
    required int uprightWidth,
    required int uprightHeight,
    double marginRatio = 0.08,
  }) {
    final width = boxRight - boxLeft;
    final height = boxBottom - boxTop;
    final maxSide = width > height ? width : height;
    final halfSide = (maxSide * (1.0 + 2.0 * marginRatio)) / 2.0;
    final cx = (boxLeft + boxRight) * 0.5;
    final cy = (boxTop + boxBottom) * 0.5;

    final left = (cx - halfSide).round().clamp(0, uprightWidth - 1);
    final top = (cy - halfSide).round().clamp(0, uprightHeight - 1);
    final right = (cx + halfSide).round().clamp(left + 1, uprightWidth);
    final bottom = (cy + halfSide).round().clamp(top + 1, uprightHeight);
    return [left, top, right, bottom];
  }

  /// Directly extracts, rotates, and resizes a single face ROI from raw camera planes
  /// into a pre-allocated RGB [outRgbBytes] buffer of length `outWidth * outHeight * 3`.
  /// Avoids converting or rotating background pixels and eliminates `img.Image` allocations.
  static bool extractRoiRgbIntoBuffer({
    required RawCameraFrameSnapshot frame,
    required int cropLeft,
    required int cropTop,
    required int cropRight,
    required int cropBottom,
    required Uint8List outRgbBytes,
    int outWidth = 112,
    int outHeight = 112,
  }) {
    final srcW = frame.width;
    final srcH = frame.height;
    final cropW = cropRight - cropLeft;
    final cropH = cropBottom - cropTop;
    if (cropW <= 0 ||
        cropH <= 0 ||
        outRgbBytes.length < outWidth * outHeight * 3) {
      return false;
    }

    final angle = frame.sensorOrientation;
    final swapped = angle == 90 || angle == 270;
    final uprightW = swapped ? srcH : srcW;
    final uprightH = swapped ? srcW : srcH;

    final scaleX = outWidth > 1 ? (cropW - 1) / (outWidth - 1) : 0.0;
    final scaleY = outHeight > 1 ? (cropH - 1) / (outHeight - 1) : 0.0;

    // Precompute 1D coordinate and fixed-point 8-bit fractional tables (0..256).
    final ux0Arr = Int32List(outWidth);
    final ux1Arr = Int32List(outWidth);
    final fxArr = Int32List(outWidth);
    for (int ox = 0; ox < outWidth; ox++) {
      final uxF = cropLeft + ox * scaleX;
      final u0 = uxF.floor().clamp(0, uprightW - 1);
      ux0Arr[ox] = u0;
      ux1Arr[ox] = (u0 + 1).clamp(0, uprightW - 1);
      fxArr[ox] = ((uxF - u0) * 256.0).round().clamp(0, 256);
    }

    final uy0Arr = Int32List(outHeight);
    final uy1Arr = Int32List(outHeight);
    final fyArr = Int32List(outHeight);
    for (int oy = 0; oy < outHeight; oy++) {
      final uyF = cropTop + oy * scaleY;
      final u0 = uyF.floor().clamp(0, uprightH - 1);
      uy0Arr[oy] = u0;
      uy1Arr[oy] = (u0 + 1).clamp(0, uprightH - 1);
      fyArr[oy] = ((uyF - u0) * 256.0).round().clamp(0, 256);
    }

    if (frame.formatGroup == ImageFormatGroup.bgra8888 &&
        frame.planeBytes.isNotEmpty) {
      final bytes = frame.planeBytes[0];
      final rowStride = frame.planeRowStrides[0];
      int outIdx = 0;
      for (int oy = 0; oy < outHeight; oy++) {
        final uy = uy0Arr[oy];
        for (int ox = 0; ox < outWidth; ox++) {
          final ux = ux0Arr[ox];
          final sx = _mapUprightToSrcX(ux, uy, angle, srcW);
          final sy = _mapUprightToSrcY(ux, uy, angle, srcH);
          final p = sy * rowStride + sx * 4;
          outRgbBytes[outIdx++] = bytes[p + 2];
          outRgbBytes[outIdx++] = bytes[p + 1];
          outRgbBytes[outIdx++] = bytes[p];
        }
      }
      return true;
    }

    final isNv21 = frame.formatGroup == ImageFormatGroup.nv21 &&
        frame.planeBytes.isNotEmpty;
    final isYuv420 = frame.formatGroup == ImageFormatGroup.yuv420 &&
        frame.planeBytes.length >= 3;
    if (!isNv21 && !isYuv420) return false;

    final yBytes = frame.planeBytes[0];
    final rawStride0 =
        frame.planeRowStrides.isNotEmpty ? frame.planeRowStrides[0] : srcW;
    final yRowStride = isNv21
        ? (rawStride0 >= srcW &&
                yBytes.length >= rawStride0 * srcH + (srcH >> 1) * rawStride0
            ? rawStride0
            : srcW)
        : rawStride0;
    final nv21FrameSize = yRowStride * srcH;
    final nv21MaxIdx = yBytes.length - 1;
    if (isNv21 && nv21MaxIdx < 1) return false;

    final uBytes = isYuv420 ? frame.planeBytes[1] : yBytes;
    final vBytes = isYuv420 ? frame.planeBytes[2] : yBytes;
    final uRowStride = isYuv420 ? frame.planeRowStrides[1] : 0;
    final vRowStride = isYuv420 ? frame.planeRowStrides[2] : 0;
    final uPixelStride = isYuv420 ? (frame.planePixelStrides[1] ?? 1) : 1;
    final vPixelStride = isYuv420 ? (frame.planePixelStrides[2] ?? 1) : 1;

    int outIdx = 0;
    for (int oy = 0; oy < outHeight; oy++) {
      final uy0 = uy0Arr[oy];
      final uy1 = uy1Arr[oy];
      final fy = fyArr[oy];
      final ify = 256 - fy;

      for (int ox = 0; ox < outWidth; ox++) {
        final ux0 = ux0Arr[ox];
        final ux1 = ux1Arr[ox];
        final fx = fxArr[ox];
        final ifx = 256 - fx;

        final int sx00, sy00, sx10, sy10, sx01, sy01, sx11, sy11;
        if (angle == 90) {
          sx00 = uy0; sy00 = srcH - 1 - ux0;
          sx10 = uy0; sy10 = srcH - 1 - ux1;
          sx01 = uy1; sy01 = srcH - 1 - ux0;
          sx11 = uy1; sy11 = srcH - 1 - ux1;
        } else if (angle == 270) {
          sx00 = srcW - 1 - uy0; sy00 = ux0;
          sx10 = srcW - 1 - uy0; sy10 = ux1;
          sx01 = srcW - 1 - uy1; sy01 = ux0;
          sx11 = srcW - 1 - uy1; sy11 = ux1;
        } else if (angle == 180) {
          sx00 = srcW - 1 - ux0; sy00 = srcH - 1 - uy0;
          sx10 = srcW - 1 - ux1; sy10 = srcH - 1 - uy0;
          sx01 = srcW - 1 - ux0; sy01 = srcH - 1 - uy1;
          sx11 = srcW - 1 - ux1; sy11 = srcH - 1 - uy1;
        } else {
          sx00 = ux0; sy00 = uy0;
          sx10 = ux1; sy10 = uy0;
          sx01 = ux0; sy01 = uy1;
          sx11 = ux1; sy11 = uy1;
        }

        // Fixed-point 16-bit bilinear luma interpolation (zero float ops).
        final w00 = ifx * ify;
        final w10 = fx * ify;
        final w01 = ifx * fy;
        final w11 = fx * fy;
        final yp = (yBytes[sy00 * yRowStride + sx00] * w00 +
                yBytes[sy10 * yRowStride + sx10] * w10 +
                yBytes[sy01 * yRowStride + sx01] * w01 +
                yBytes[sy11 * yRowStride + sx11] * w11 +
                32768) >>
            16;

        final uvSx = fx < 128 ? (fy < 128 ? sx00 : sx01) : (fy < 128 ? sx10 : sx11);
        final uvSy = fx < 128 ? (fy < 128 ? sy00 : sy01) : (fy < 128 ? sy10 : sy11);

        final int up;
        final int vp;
        if (isNv21) {
          var uvIdx = nv21FrameSize + (uvSy >> 1) * yRowStride + (uvSx & ~1);
          if (uvIdx < 0) {
            uvIdx = 0;
          } else if (uvIdx >= nv21MaxIdx) {
            uvIdx = nv21MaxIdx - 1;
          }
          vp = yBytes[uvIdx] - 128;
          up = yBytes[uvIdx + 1] - 128;
        } else {
          final uvCol = uvSx >> 1;
          final uvRow = uvSy >> 1;
          up = uBytes[uvRow * uRowStride + uvCol * uPixelStride] - 128;
          vp = vBytes[uvRow * vRowStride + uvCol * vPixelStride] - 128;
        }

        // Fixed-point BT.601 YUV -> RGB (scaled by 1024).
        final r = yp + ((1436 * vp + 512) >> 10);
        final g = yp - ((352 * up + 731 * vp + 512) >> 10);
        final b = yp + ((1815 * up + 512) >> 10);

        outRgbBytes[outIdx++] = r < 0 ? 0 : (r > 255 ? 255 : r);
        outRgbBytes[outIdx++] = g < 0 ? 0 : (g > 255 ? 255 : g);
        outRgbBytes[outIdx++] = b < 0 ? 0 : (b > 255 ? 255 : b);
      }
    }
    return true;
  }

  static int _mapUprightToSrcX(int ux, int uy, int angle, int srcW) {
    if (angle == 90) return uy;
    if (angle == 270) return srcW - 1 - uy;
    if (angle == 180) return srcW - 1 - ux;
    return ux;
  }

  static int _mapUprightToSrcY(int ux, int uy, int angle, int srcH) {
    if (angle == 90) return srcH - 1 - ux;
    if (angle == 270) return ux;
    if (angle == 180) return srcH - 1 - uy;
    return uy;
  }

  /// Packs flat RGB bytes `[0..255]` directly into a reusable flat [Float32List]
  /// (`[1 * H * W * 3]`) normalized by `(channel - mean) / std` with zero allocations.
  static void packRgbBytesIntoFloat32({
    required Uint8List rgbBytes,
    required Float32List outFloat32,
    required int width,
    required int height,
    double mean = 128.0,
    double std = 128.0,
  }) {
    final invStd = 1.0 / std;
    final total = width * height * 3;
    for (int i = 0; i < total; i++) {
      outFloat32[i] = (rgbBytes[i] - mean) * invStd;
    }
  }

  /// Packs flat RGB bytes `[0..255]` directly into a pre-allocated `[1, H, W, 3]` tensor
  /// normalized by `(channel - mean) / std` with zero allocations.
  static void packRgbBytesIntoTensor4D({
    required Uint8List rgbBytes,
    required List<List<List<List<double>>>> tensor4D,
    required int width,
    required int height,
    double mean = 128.0,
    double std = 128.0,
  }) {
    final invStd = 1.0 / std;
    final batch = tensor4D[0];
    int srcIdx = 0;
    for (int y = 0; y < height; y++) {
      final row = batch[y];
      for (int x = 0; x < width; x++) {
        final px = row[x];
        px[0] = (rgbBytes[srcIdx++] - mean) * invStd;
        px[1] = (rgbBytes[srcIdx++] - mean) * invStd;
        px[2] = (rgbBytes[srcIdx++] - mean) * invStd;
      }
    }
  }

  /// Encodes an RGB [img.Image] (with even width & height) into NV21 bytes (`Y` + interleaved `VU`)
  /// to simulate Android live camera frames for pipeline diagnostics.
  static Uint8List rgbImageToNv21Bytes(img.Image rgb) {
    final w = rgb.width;
    final h = rgb.height;
    final frameSize = w * h;
    final nv21 = Uint8List(frameSize + (frameSize >> 1));

    for (int y = 0; y < h; y++) {
      final rowOff = y * w;
      for (int x = 0; x < w; x++) {
        final p = rgb.getPixel(x, y);
        final r = p.r.toInt();
        final g = p.g.toInt();
        final b = p.b.toInt();

        final yVal = ((66 * r + 129 * g + 25 * b + 128) >> 8) + 16;
        nv21[rowOff + x] = yVal < 0 ? 0 : (yVal > 255 ? 255 : yVal);

        if ((y & 1) == 0 && (x & 1) == 0) {
          final uVal = ((-38 * r - 74 * g + 112 * b + 128) >> 8) + 128;
          final vVal = ((112 * r - 94 * g - 18 * b + 128) >> 8) + 128;
          final uvIdx = frameSize + (y >> 1) * w + x;
          nv21[uvIdx] = vVal < 0 ? 0 : (vVal > 255 ? 255 : vVal);
          nv21[uvIdx + 1] = uVal < 0 ? 0 : (uVal > 255 ? 255 : uVal);
        }
      }
    }
    return nv21;
  }

  /// Packs flat Float32 tensor `[1, H, W, 3]` directly into a pre-allocated `[1, H, W, 3]` tensor.
  static void copyFloat32IntoTensor4D({
    required Float32List buffer,
    required List<List<List<List<double>>>> tensor4D,
    required int width,
    required int height,
  }) {
    final batch = tensor4D[0];
    int idx = 0;
    for (int y = 0; y < height; y++) {
      final row = batch[y];
      for (int x = 0; x < width; x++) {
        final px = row[x];
        px[0] = buffer[idx++];
        px[1] = buffer[idx++];
        px[2] = buffer[idx++];
      }
    }
  }

  static img.Image? _rawPlanesToUprightImage({
    required int width,
    required int height,
    required ImageFormatGroup formatGroup,
    required int sensorOrientation,
    required List<Uint8List> planeBytes,
    required List<int> planeRowStrides,
    required List<int?> planePixelStrides,
  }) {
    img.Image? converted;
    if (formatGroup == ImageFormatGroup.yuv420 && planeBytes.length >= 3) {
      converted = _convertRawYuv420ToImage(
        width: width,
        height: height,
        yBytes: planeBytes[0],
        uBytes: planeBytes[1],
        vBytes: planeBytes[2],
        yRowStride: planeRowStrides[0],
        uRowStride: planeRowStrides[1],
        vRowStride: planeRowStrides[2],
        uPixelStride: planePixelStrides[1] ?? 1,
        vPixelStride: planePixelStrides[2] ?? 1,
      );
    } else if (formatGroup == ImageFormatGroup.bgra8888 &&
        planeBytes.isNotEmpty) {
      converted = img.Image.fromBytes(
        width: width,
        height: height,
        bytes: planeBytes[0].buffer,
        order: img.ChannelOrder.bgra,
        rowStride: planeRowStrides[0],
      );
    } else if (formatGroup == ImageFormatGroup.nv21 && planeBytes.isNotEmpty) {
      converted = _convertRawNv21ToImage(
        width: width,
        height: height,
        bytes: planeBytes[0],
      );
    }
    if (converted == null) return null;

    if (sensorOrientation == 90) {
      return img.copyRotate(converted, angle: 90);
    } else if (sensorOrientation == 180) {
      return img.copyRotate(converted, angle: 180);
    } else if (sensorOrientation == 270) {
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

  static img.Image _convertRawYuv420ToImage({
    required int width,
    required int height,
    required Uint8List yBytes,
    required Uint8List uBytes,
    required Uint8List vBytes,
    required int yRowStride,
    required int uRowStride,
    required int vRowStride,
    required int uPixelStride,
    required int vPixelStride,
  }) {
    final out = img.Image(width: width, height: height);

    for (int y = 0; y < height; y++) {
      final yRow = y * yRowStride;
      final uvRow = (y >> 1) * uRowStride;
      final vvRow = (y >> 1) * vRowStride;
      for (int x = 0; x < width; x++) {
        final uvCol = x >> 1;
        final yp = yBytes[yRow + x];
        final up = uBytes[uvRow + uvCol * uPixelStride];
        final vp = vBytes[vvRow + uvCol * vPixelStride];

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

  static img.Image _convertRawNv21ToImage({
    required int width,
    required int height,
    required Uint8List bytes,
  }) {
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
}
