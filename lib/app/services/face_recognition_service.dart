import 'dart:math' as math;

import 'package:face_recog_app/app/core/utils/image_utils.dart';
import 'package:get/get.dart';
import 'package:image/image.dart' as img;
import 'package:tflite_flutter/tflite_flutter.dart';

class FaceRecognitionService extends GetxService {
  static const String _modelAsset = 'assets/models/mobilefacenet.tflite';

  /// Recommended cosine similarity threshold for 1-to-1 MobileFaceNet matching.
  static const double matchThreshold = 0.72;

  Interpreter? _interpreter;
  int _inputHeight = 112;
  int _inputWidth = 112;
  int _embeddingSize = 192;

  Future<void> ensureLoaded() async {
    if (_interpreter != null) return;
    _interpreter = await Interpreter.fromAsset(_modelAsset);
    final inShape = _interpreter!.getInputTensor(0).shape;
    final outShape = _interpreter!.getOutputTensor(0).shape;
    if (inShape.length >= 4) {
      _inputHeight = inShape[1];
      _inputWidth = inShape[2];
    }
    if (outShape.isNotEmpty) {
      _embeddingSize = outShape.last;
    }
  }

  /// Extracts an L2-normalized embedding vector from a cropped face image.
  Future<List<double>> extractEmbedding(img.Image faceCrop) async {
    await ensureLoaded();

    final input = ImageUtils.imageToFloatTensor(
      faceCrop,
      width: _inputWidth,
      height: _inputHeight,
      mean: 128.0,
      std: 128.0,
    );

    final output = List.generate(
      1,
      (_) => List<double>.filled(_embeddingSize, 0.0),
    );
    _interpreter!.run(input, output);

    return _l2Normalize(output[0]);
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
