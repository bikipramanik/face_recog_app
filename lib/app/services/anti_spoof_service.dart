import 'dart:io';
import 'dart:typed_data';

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
  static const int defaultNumThreads = 2;

  Interpreter? _interpreter;
  int _inputHeight = 256;
  int _inputWidth = 256;

  int get inputWidth => _inputWidth;
  int get inputHeight => _inputHeight;

  Future<void> ensureLoaded({
    int numThreads = defaultNumThreads,
    bool useXnnPack = false,
  }) async {
    if (_interpreter != null) return;

    final sw = Stopwatch()..start();
    _interpreter = await _createInterpreter(
      numThreads: numThreads,
      useXnnPack: useXnnPack,
    );
    sw.stop();

    final inTensor = _interpreter!.getInputTensor(0);
    final inShape = inTensor.shape;
    if (inShape.length >= 4) {
      _inputHeight = inShape[1];
      _inputWidth = inShape[2];
    }

    final outTensors = _interpreter!.getOutputTensors();
    final outDesc = outTensors.map((t) => '${t.shape}(${t.type})').join(', ');
    debugPrint(
      '🛡️[AntiSpoof] Loaded in ${sw.elapsedMilliseconds}ms | '
      'in=$inShape (${inTensor.type}, params=${inTensor.params}) | out=[$outDesc]',
    );
  }

  Future<Interpreter> _createInterpreter({
    required int numThreads,
    required bool useXnnPack,
  }) async {
    if (useXnnPack && Platform.isAndroid) {
      try {
        final options = InterpreterOptions()
          ..threads = numThreads
          ..addDelegate(XNNPackDelegate());
        return await Interpreter.fromAsset(_modelAsset, options: options);
      } catch (e) {
        debugPrint(
          '⚠️[AntiSpoof] XNNPACK delegate failed ($e), falling back to CPU ($numThreads threads).',
        );
      }
    }
    final cpuOptions = InterpreterOptions()..threads = numThreads;
    return Interpreter.fromAsset(_modelAsset, options: cpuOptions);
  }

  /// Runs quality gates (brightness + sharpness) and passive anti-spoofing inference
  /// using pre-packed isolate data.
  Future<AntiSpoofResult> checkLivenessFromPrepared(
    PreparedFaceData prepared,
  ) async {
    await ensureLoaded();

    debugPrint(
      '🛡️[AntiSpoof] Brightness=${prepared.brightness.toStringAsFixed(1)}, '
      'Sharpness=${prepared.sharpness} (min=${ImageUtils.minLaplacianSharpness})',
    );

    if (prepared.brightness < ImageUtils.minMeanLuminance) {
      return const AntiSpoofResult(
        isReal: false,
        spoofScore: 1.0,
        reason: 'Lighting is too dark. Move to a brighter area.',
      );
    }
    if (prepared.brightness > ImageUtils.maxMeanLuminance) {
      return const AntiSpoofResult(
        isReal: false,
        spoofScore: 1.0,
        reason: 'Image is overexposed. Avoid harsh backlight.',
      );
    }
    if (prepared.sharpness < ImageUtils.minLaplacianSharpness) {
      return const AntiSpoofResult(
        isReal: false,
        spoofScore: 1.0,
        reason: 'Image is too blurry. Hold steady in good lighting.',
      );
    }

    return _runSpoofInference(prepared.antiSpoofInput);
  }

  /// Runs sharpness + passive anti-spoofing inference on a cropped face image.
  Future<AntiSpoofResult> checkLiveness(img.Image faceCrop) async {
    await ensureLoaded();

    final brightness = ImageUtils.estimateImageBrightness(faceCrop);
    if (brightness < ImageUtils.minMeanLuminance) {
      return const AntiSpoofResult(
        isReal: false,
        spoofScore: 1.0,
        reason: 'Lighting is too dark. Move to a brighter area.',
      );
    }
    if (brightness > ImageUtils.maxMeanLuminance) {
      return const AntiSpoofResult(
        isReal: false,
        spoofScore: 1.0,
        reason: 'Image is overexposed. Avoid harsh backlight.',
      );
    }

    final sharpness = ImageUtils.laplacianSharpness(faceCrop);
    debugPrint(
      '🛡️[AntiSpoof] Laplacian sharpness: $sharpness (min: ${ImageUtils.minLaplacianSharpness})',
    );
    if (sharpness < ImageUtils.minLaplacianSharpness) {
      return const AntiSpoofResult(
        isReal: false,
        spoofScore: 1.0,
        reason: 'Image is too blurry. Hold steady in good lighting.',
      );
    }

    final input = ImageUtils.imageToFloat32Buffer(
      faceCrop,
      width: _inputWidth,
      height: _inputHeight,
      mean: 0.0,
      std: 255.0,
    );
    return _runSpoofInference(input);
  }

  AntiSpoofResult _runSpoofInference(Float32List inputBuffer) {
    final sw = Stopwatch()..start();
    final inTensor = _interpreter!.getInputTensor(0);
    final outputTensors = _interpreter!.getOutputTensors();

    // Compute input value range for diagnostic verification.
    double inMin = double.infinity;
    double inMax = double.negativeInfinity;
    double inSum = 0.0;
    for (int i = 0; i < inputBuffer.length; i++) {
      final v = inputBuffer[i];
      if (v < inMin) inMin = v;
      if (v > inMax) inMax = v;
      inSum += v;
    }
    final inMean = inputBuffer.isEmpty ? 0.0 : inSum / inputBuffer.length;

    final outputs = <int, Object>{};
    for (int i = 0; i < outputTensors.length; i++) {
      final shape = outputTensors[i].shape;
      final cols = shape.isNotEmpty ? shape.last : 1;
      outputs[i] = List.generate(1, (_) => List<double>.filled(cols, 0.0));
    }

    _interpreter!.runForMultipleInputs(
      [inputBuffer.reshape([1, _inputHeight, _inputWidth, 3])],
      outputs,
    );
    sw.stop();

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

      debugPrint(
        '🔬[AntiSpoof Diag] in=${inTensor.shape}(${inTensor.type}) '
        'range=[${inMin.toStringAsFixed(3)}, ${inMax.toStringAsFixed(3)}], '
        'mean=${inMean.toStringAsFixed(3)} | '
        'out0=${outputTensors[0].shape}: ${clssPred.map((v) => v.toStringAsFixed(3)).toList()} | '
        'out1=${outputTensors[1].shape}: ${leafMask.map((v) => v.toStringAsFixed(3)).toList()}',
      );
    } else if (outputs.length == 1) {
      final pred = (outputs[0] as List<List<double>>)[0];
      spoofScore = pred.isNotEmpty ? pred[0] : 1.0;
      debugPrint(
        '🔬[AntiSpoof Diag] in=${inTensor.shape}(${inTensor.type}) '
        'range=[${inMin.toStringAsFixed(3)}, ${inMax.toStringAsFixed(3)}] | '
        'out0=${outputTensors[0].shape}: $pred',
      );
    }

    final realProb = (1.0 - spoofScore).clamp(0.0, 1.0);
    debugPrint(
      '⏱️[AntiSpoof] Inference: ${sw.elapsedMilliseconds}ms | '
      'spoofProb=${spoofScore.toStringAsFixed(4)} | '
      'realProb=${realProb.toStringAsFixed(4)}',
    );

    final isReal = spoofScore < spoofThreshold;
    return AntiSpoofResult(
      isReal: isReal,
      spoofScore: spoofScore,
      reason: isReal
          ? null
          : 'Spoof detected (photo or screen). Please use a live face.',
    );
  }

  /// Optional diagnostic helper to compare CPU vs XNNPACK on the exact same input buffer.
  Future<void> benchmarkCpuVsXnnPack(Float32List inputBuffer) async {
    for (final useXnn in [false, true]) {
      try {
        final interp = await _createInterpreter(
          numThreads: defaultNumThreads,
          useXnnPack: useXnn,
        );
        final outTensors = interp.getOutputTensors();
        final outputs = <int, Object>{};
        for (int i = 0; i < outTensors.length; i++) {
          final cols = outTensors[i].shape.isNotEmpty ? outTensors[i].shape.last : 1;
          outputs[i] = List.generate(1, (_) => List<double>.filled(cols, 0.0));
        }
        final sw = Stopwatch()..start();
        interp.runForMultipleInputs(
          [inputBuffer.reshape([1, _inputHeight, _inputWidth, 3])],
          outputs,
        );
        sw.stop();
        double score = 1.0;
        if (outputs.length >= 2) {
          final c = (outputs[0] as List<List<double>>)[0];
          final m = (outputs[1] as List<List<double>>)[0];
          final len = c.length < m.length ? c.length : m.length;
          double s = 0.0;
          for (int i = 0; i < len; i++) {
            s += c[i].abs() * m[i];
          }
          score = s;
        }
        debugPrint(
          '🧪[AntiSpoof Benchmark] xnnpack=$useXnn | '
          'time=${sw.elapsedMilliseconds}ms | spoofScore=${score.toStringAsFixed(4)}',
        );
        interp.close();
      } catch (e) {
        debugPrint('🧪[AntiSpoof Benchmark] xnnpack=$useXnn failed: $e');
      }
    }
  }

  @override
  void onClose() {
    _interpreter?.close();
    super.onClose();
  }
}
