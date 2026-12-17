import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:face_recog_app/app/core/utils/image_utils.dart';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:image/image.dart' as img;
import 'package:tflite_flutter/tflite_flutter.dart';

class FaceRecognitionService extends GetxService {
  static const String _modelAsset = 'assets/models/mobilefacenet.tflite';

  /// Recommended cosine similarity threshold for 1-to-1 MobileFaceNet matching.
  /// Calibrate on target devices using genuine vs. impostor score distributions.
  static const double matchThreshold = 0.72;

  /// Configurable thread count for benchmarking (2 vs 4 threads).
  static const int defaultNumThreads = 2;

  Interpreter? _interpreter;
  int _inputHeight = 112;
  int _inputWidth = 112;
  int _embeddingSize = 192;

  int get inputWidth => _inputWidth;
  int get inputHeight => _inputHeight;

  Future<void> ensureLoaded({
    int numThreads = defaultNumThreads,
    bool useXnnPack = true,
  }) async {
    if (_interpreter != null) return;

    final sw = Stopwatch()..start();
    _interpreter = await _createInterpreter(
      numThreads: numThreads,
      useXnnPack: useXnnPack,
    );
    sw.stop();

    final inTensor = _interpreter!.getInputTensor(0);
    final outTensor = _interpreter!.getOutputTensor(0);
    final inShape = inTensor.shape;
    final outShape = outTensor.shape;
    if (inShape.length >= 4) {
      _inputHeight = inShape[1];
      _inputWidth = inShape[2];
    }
    if (outShape.isNotEmpty) {
      _embeddingSize = outShape.last;
    }

    debugPrint(
      '🧠[FaceRecog] Loaded in ${sw.elapsedMilliseconds}ms | '
      'in=$inShape (${inTensor.type}, params=${inTensor.params}) | '
      'out=$outShape (${outTensor.type})',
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
          '⚠️[FaceRecog] XNNPACK delegate failed ($e), falling back to CPU ($numThreads threads).',
        );
      }
    }
    final cpuOptions = InterpreterOptions()..threads = numThreads;
    return Interpreter.fromAsset(_modelAsset, options: cpuOptions);
  }

  /// Extracts an L2-normalized embedding from a pre-packed `[1, H, W, 3]` Float32 buffer.
  Future<List<double>> extractEmbeddingFromBuffer(Float32List inputBuffer) async {
    await ensureLoaded();

    final sw = Stopwatch()..start();
    final output = List.generate(
      1,
      (_) => List<double>.filled(_embeddingSize, 0.0),
    );
    _interpreter!.run(
      inputBuffer.reshape([1, _inputHeight, _inputWidth, 3]),
      output,
    );
    sw.stop();
    debugPrint('⏱️[FaceRecog] Inference: ${sw.elapsedMilliseconds}ms');

    return _l2Normalize(output[0]);
  }

  /// Extracts an L2-normalized embedding vector from a cropped face image.
  Future<List<double>> extractEmbedding(img.Image faceCrop) async {
    await ensureLoaded();
    final buffer = ImageUtils.imageToFloat32Buffer(
      faceCrop,
      width: _inputWidth,
      height: _inputHeight,
      mean: 128.0,
      std: 128.0,
    );
    return extractEmbeddingFromBuffer(buffer);
  }

  /// Computes cosine similarity in `[-1.0, 1.0]` between two embeddings.
  double cosineSimilarity(List<double> a, List<double> b) {
    if (a.length != b.length || a.isEmpty) return 0.0;
    double dot = 0.0;
    double normA = 0.0;
    double normB = 0.0;
    for (int i = 0; i < a.length; i++) {
      dot += a[i] * b[i];
      normA += a[i] * a[i];
      normB += b[i] * b[i];
    }
    final denom = math.sqrt(normA) * math.sqrt(normB);
    if (denom == 0.0) return 0.0;
    return dot / denom;
  }

  List<double> _l2Normalize(List<double> vector) {
    double sumSq = 0.0;
    for (final v in vector) {
      sumSq += v * v;
    }
    final norm = math.sqrt(sumSq);
    if (norm == 0.0) return vector;
    return vector.map((v) => v / norm).toList();
  }

  @override
  void onClose() {
    _interpreter?.close();
    super.onClose();
  }
}
