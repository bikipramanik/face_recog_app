import 'package:face_recog_app/app/core/utils/image_utils.dart';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:image/image.dart' as img;
import 'package:tflite_flutter/tflite_flutter.dart';

class AntiSpoofResult {
  final bool isReal;
  final double spoofScore;
  final String? reason;

  const AntiSpoofResult({
    required this.isReal,
    required this.spoofScore,
    this.reason,
  });
}

class AntiSpoofService extends GetxService {
  static const String _modelAsset = 'assets/models/FaceAntiSpoofing.tflite';

  /// Spoof score threshold for Deep Tree Learning (`< threshold` => real).
  static const double spoofThreshold = 0.20;
  static const int minLaplacianSharpness = 40;

  Interpreter? _interpreter;
  int _inputHeight = 256;
  int _inputWidth = 256;

  Future<void> ensureLoaded() async {
    if (_interpreter != null) return;
    _interpreter = await Interpreter.fromAsset(_modelAsset);
    final inShape = _interpreter!.getInputTensor(0).shape;
    if (inShape.length >= 4) {
      _inputHeight = inShape[1];
      _inputWidth = inShape[2];
    }
  }

  /// Runs sharpness + passive anti-spoofing inference on a cropped face image.
  Future<AntiSpoofResult> checkLiveness(img.Image faceCrop) async {
    await ensureLoaded();

    final sharpness = _laplacianSharpness(faceCrop);
    debugPrint('🛡️[AntiSpoof] Laplacian sharpness: $sharpness (min: $minLaplacianSharpness)');
    if (sharpness < minLaplacianSharpness) {
      return const AntiSpoofResult(
        isReal: false,
        spoofScore: 1.0,
        reason: 'Image is too blurry. Hold steady in good lighting.',
      );
    }

    final input = ImageUtils.imageToFloatTensor(
      faceCrop,
      width: _inputWidth,
      height: _inputHeight,
      mean: 0.0,
      std: 255.0,
    );

    final outputTensors = _interpreter!.getOutputTensors();
    final outputs = <int, Object>{};
    for (int i = 0; i < outputTensors.length; i++) {
      final shape = outputTensors[i].shape;
      final cols = shape.isNotEmpty ? shape.last : 1;
      outputs[i] = List.generate(1, (_) => List<double>.filled(cols, 0.0));
    }

    _interpreter!.runForMultipleInputs([input], outputs);

    double spoofScore = 1.0;
    if (outputs.length >= 2) {
      final clssPred = (outputs[0] as List<List<double>>)[0];
      final leafMask = (outputs[1] as List<List<double>>)[0];
      double sum = 0.0;
      final len = clssPred.length < leafMask.length
          ? clssPred.length
          : leafMask.length;
      for (int i = 0; i < len; i++) {
        sum += clssPred[i].abs() * leafMask[i];
      }
      spoofScore = sum;
    } else if (outputs.length == 1) {
      final pred = (outputs[0] as List<List<double>>)[0];
      spoofScore = pred.isNotEmpty ? pred[0] : 1.0;
    }

    final isReal = spoofScore < spoofThreshold;
    return AntiSpoofResult(
      isReal: isReal,
      spoofScore: spoofScore,
      reason: isReal
          ? null
          : 'Spoof detected (photo or screen). Please use a live face.',
    );
  }

  /// Estimates sharpness using a 3x3 Laplacian filter on a 256x256 grayscale crop.
  int _laplacianSharpness(img.Image source) {
    final resized = img.copyResize(source, width: 256, height: 256);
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

  @override
  void onClose() {
    _interpreter?.close();
    super.onClose();
  }
}
