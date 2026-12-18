import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:face_recog_app/app/core/utils/image_utils.dart';
import 'package:face_recog_app/app/data/models/registered_face.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:image/image.dart' as img;
import 'package:tflite_flutter/tflite_flutter.dart';

class FaceRoiRequest {
  final int trackingId;
  final double boxLeft;
  final double boxTop;
  final double boxRight;
  final double boxBottom;

  const FaceRoiRequest({
    required this.trackingId,
    required this.boxLeft,
    required this.boxTop,
    required this.boxRight,
    required this.boxBottom,
  });
}

class CameraFrameTransfer {
  final RawCameraFrameSnapshot snapshot;
  final int copyUs;

  const CameraFrameTransfer._({
    required this.snapshot,
    required this.copyUs,
  });

  /// Synchronously snapshots camera plane bytes before `CameraImage` is recycled.
  factory CameraFrameTransfer.capture(
    CameraImage image,
    CameraDescription camera,
  ) {
    final sw = Stopwatch()..start();
    final snapshot = RawCameraFrameSnapshot.fromCameraImage(image, camera);
    sw.stop();
    return CameraFrameTransfer._(
      snapshot: snapshot,
      copyUs: sw.elapsedMicroseconds,
    );
  }
}

class FaceRoiMatchResult {
  final int trackingId;
  final bool isMatch;
  final String? matchedPersonId;
  final String? matchedName;
  final double? similarity;
  final double? margin;
  final int cropUs;
  final int convertUs;
  final int preprocessUs;
  final int inferenceUs;
  final int compareUs;
  final int workerStartEpochUs;
  final int workerPreprocessDoneEpochUs;
  final int workerInferenceDoneEpochUs;
  final int workerCompareDoneEpochUs;

  const FaceRoiMatchResult({
    required this.trackingId,
    required this.isMatch,
    this.matchedPersonId,
    this.matchedName,
    this.similarity,
    this.margin,
    required this.cropUs,
    required this.convertUs,
    required this.preprocessUs,
    required this.inferenceUs,
    required this.compareUs,
    required this.workerStartEpochUs,
    required this.workerPreprocessDoneEpochUs,
    required this.workerInferenceDoneEpochUs,
    required this.workerCompareDoneEpochUs,
  });
}

class BenchmarkEntry {
  final String configName;
  final int faceCount;
  final double firstResultMs;
  final double allResultsMs;
  final double avgInferenceMs;
  final double rssDeltaMb;

  const BenchmarkEntry({
    required this.configName,
    required this.faceCount,
    required this.firstResultMs,
    required this.allResultsMs,
    required this.avgInferenceMs,
    required this.rssDeltaMb,
  });
}

class _CachedIdentity {
  final String personId;
  final String name;
  final List<Float32List> unitEmbeddings;

  const _CachedIdentity({
    required this.personId,
    required this.name,
    required this.unitEmbeddings,
  });
}

class _WorkerHandle {
  final int index;
  final Isolate isolate;
  final SendPort sendPort;
  final ReceivePort responsePort;
  final StreamSubscription<dynamic> subscription;
  final int inputHeight;
  final int inputWidth;
  final int embeddingSize;
  bool isBusy = false;

  _WorkerHandle({
    required this.index,
    required this.isolate,
    required this.sendPort,
    required this.responsePort,
    required this.subscription,
    required this.inputHeight,
    required this.inputWidth,
    required this.embeddingSize,
  });

  Future<void> dispose() async {
    await subscription.cancel();
    responsePort.close();
    isolate.kill(priority: Isolate.immediate);
  }
}

class FaceRecognitionService extends GetxService {
  static const String _modelAsset = 'assets/models/mobilefacenet.tflite';

  /// Recommended cosine similarity threshold for 1-to-1 MobileFaceNet matching.
  /// Calibrate on target devices using genuine vs. impostor score distributions.
  static const double matchThreshold = 0.72;

  /// Minimum top-1 vs top-2 person similarity margin (0.0 = disabled, log-only).
  static const double matchMarginThreshold = 0.0;

  /// Default single-interpreter thread count (used at startup for Register/Verify).
  static const int defaultNumThreads = 2;

  Future<void>? _loadFuture;
  bool _isLoaded = false;
  Uint8List? _modelBytes;

  int _inputHeight = 112;
  int _inputWidth = 112;
  int _embeddingSize = 192;

  final List<_WorkerHandle> _workers = [];
  int _nextRequestId = 1;
  final Map<int, Completer<List<double>>> _embeddingCompleters = {};
  final Map<int, Completer<FaceRoiMatchResult>> _roiCompleters = {};

  // Main-isolate fallback state (only used if background worker fails to load).
  Interpreter? _fallbackInterpreter;
  Float32List? _fallbackInputFloat32;
  List<List<double>>? _fallbackOutput2D;
  Uint8List? _fallbackRgbBytes;
  bool _fallbackBusy = false;
  List<_CachedIdentity> _cachedIdentities = const [];

  int get inputWidth => _inputWidth;
  int get inputHeight => _inputHeight;
  bool get isUsingWorkerIsolate => _workers.isNotEmpty;
  int get activeWorkerCount => _workers.isNotEmpty ? _workers.length : 1;

  Future<void> ensureLoaded({
    int numThreads = defaultNumThreads,
    bool useXnnPack = true,
  }) {
    if (_isLoaded) return Future.value();
    return _loadFuture ??= _performLoad(
      numThreads: numThreads,
      useXnnPack: useXnnPack,
    );
  }

  Future<void> _performLoad({
    required int numThreads,
    required bool useXnnPack,
  }) async {
    final sw = Stopwatch()..start();
    try {
      final byteData = await rootBundle.load(_modelAsset);
      _modelBytes = byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        byteData.lengthInBytes,
      );
    } catch (e, st) {
      debugPrint('❌[FaceRecog] Failed to load model asset bytes: $e\n$st');
    }

    final primary = await _spawnWorker(
      index: 0,
      numThreads: numThreads,
      useXnnPack: useXnnPack,
    );

    if (primary != null) {
      _workers.add(primary);
      _inputHeight = primary.inputHeight;
      _inputWidth = primary.inputWidth;
      _embeddingSize = primary.embeddingSize;
      if (_cachedIdentities.isNotEmpty) {
        _pushIdentitiesToWorker(primary, _cachedIdentities);
      }
      debugPrint(
        '🧠[FaceRecog] Primary worker loaded via fromBuffer in ${sw.elapsedMilliseconds}ms | '
        'in=[1, $_inputHeight, $_inputWidth, 3] | out=[1, $_embeddingSize]',
      );
    } else {
      debugPrint(
        '⚠️[FaceRecog] Worker isolate unavailable; falling back to MAIN-FALLBACK on UI isolate.',
      );
      _fallbackInterpreter = await _createInterpreter(
        modelBytes: _modelBytes,
        numThreads: numThreads,
        useXnnPack: useXnnPack,
      );
      final inTensor = _fallbackInterpreter!.getInputTensor(0);
      final outTensor = _fallbackInterpreter!.getOutputTensor(0);
      final inShape = inTensor.shape;
      final outShape = outTensor.shape;
      if (inShape.length >= 4) {
        _inputHeight = inShape[1];
        _inputWidth = inShape[2];
      }
      if (outShape.isNotEmpty) {
        _embeddingSize = outShape.last;
      }
      _fallbackInputFloat32 = Float32List(_inputHeight * _inputWidth * 3);
      _fallbackOutput2D = [List<double>.filled(_embeddingSize, 0.0)];
      _fallbackRgbBytes = Uint8List(_inputWidth * _inputHeight * 3);
      debugPrint(
        '🧠[FaceRecog] MAIN-FALLBACK loaded in ${sw.elapsedMilliseconds}ms | '
        'in=$inShape | out=$outShape',
      );
    }
    _isLoaded = true;
  }

  /// Ensures [count] independent worker isolates (each owning 1 interpreter) are active
  /// for parallel multi-face inference. Reuses primary worker[0].
  Future<int> acquirePoolWorkers({
    int count = 2,
    int numThreadsPerWorker = 2,
    bool useXnnPack = true,
  }) async {
    await ensureLoaded();
    if (_workers.isEmpty) return 1; // Fallback mode: 1 main-isolate interpreter.

    final target = count.clamp(1, 4);
    while (_workers.length < target) {
      final idx = _workers.length;
      final worker = await _spawnWorker(
        index: idx,
        numThreads: numThreadsPerWorker,
        useXnnPack: useXnnPack,
      );
      if (worker == null) break;
      if (_cachedIdentities.isNotEmpty) {
        _pushIdentitiesToWorker(worker, _cachedIdentities);
      }
      _workers.add(worker);
    }
    debugPrint(
      '⚙️[FaceRecog] Worker pool active: ${_workers.length} worker(s) '
      '(threadsPerWorker=$numThreadsPerWorker, xnnpack=$useXnnPack)',
    );
    return _workers.length;
  }

  /// Tears down extra multi-face pool workers while keeping primary worker[0] warm.
  Future<void> releaseExtraPoolWorkers() async {
    while (_workers.length > 1) {
      final extra = _workers.removeLast();
      await extra.dispose();
    }
  }

  /// Returns the index of an idle worker, or `null` if all workers are busy.
  int? findIdleWorkerIndex() {
    if (_workers.isEmpty) {
      return _fallbackBusy ? null : 0;
    }
    for (int i = 0; i < _workers.length; i++) {
      if (!_workers[i].isBusy) return i;
    }
    return null;
  }

  Future<_WorkerHandle?> _spawnWorker({
    required int index,
    required int numThreads,
    required bool useXnnPack,
  }) async {
    final modelBytes = _modelBytes;
    if (modelBytes == null) {
      debugPrint('⚠️[FaceRecog] Worker[$index] skipped: modelBytes not loaded.');
      return null;
    }

    ReceivePort? responsePort;
    Isolate? isolate;
    StreamSubscription<dynamic>? sub;
    try {
      responsePort = ReceivePort();
      final readyCompleter = Completer<Map<String, dynamic>>();

      sub = responsePort.listen((message) {
        if (message is Map<String, dynamic>) {
          final type = message['type'] as String?;
          if (type == 'ready' && !readyCompleter.isCompleted) {
            readyCompleter.complete(message);
          } else if (type == 'embedding') {
            final id = message['reqId'] as int;
            final completer = _embeddingCompleters.remove(id);
            final err = message['error'] as String?;
            if (err != null) {
              completer?.completeError(StateError(err));
            } else {
              final data = message['embedding'] as Float32List;
              completer?.complete(data.toList());
            }
          } else if (type == 'roiResult') {
            final id = message['reqId'] as int;
            final completer = _roiCompleters.remove(id);
            final err = message['error'] as String?;
            if (err != null) {
              completer?.completeError(StateError(err));
            } else {
              completer?.complete(
                FaceRoiMatchResult(
                  trackingId: message['trackingId'] as int,
                  isMatch: message['isMatch'] as bool,
                  matchedPersonId: message['matchedPersonId'] as String?,
                  matchedName: message['matchedName'] as String?,
                  similarity: message['similarity'] as double?,
                  margin: message['margin'] as double?,
                  cropUs: message['cropUs'] as int,
                  convertUs: message['convertUs'] as int,
                  preprocessUs: message['preprocessUs'] as int,
                  inferenceUs: message['inferenceUs'] as int,
                  compareUs: message['compareUs'] as int,
                  workerStartEpochUs: message['workerStartUs'] as int,
                  workerPreprocessDoneEpochUs: message['workerPrepDoneUs'] as int,
                  workerInferenceDoneEpochUs: message['workerInferDoneUs'] as int,
                  workerCompareDoneEpochUs: message['workerCmpDoneUs'] as int,
                ),
              );
            }
          }
        }
      });

      isolate = await Isolate.spawn(
        _workerEntryPoint,
        {
          'sendPort': responsePort.sendPort,
          'modelBytes': TransferableTypedData.fromList([modelBytes]),
          'numThreads': numThreads,
          'useXnnPack': useXnnPack,
        },
        debugName: 'MobileFaceNetWorker_$index',
      );

      final ready = await readyCompleter.future.timeout(
        const Duration(seconds: 5),
      );
      if (ready['ok'] != true) {
        debugPrint(
          '⚠️[FaceRecog] Worker[$index] init error: ${ready['error']}',
        );
        await sub.cancel();
        responsePort.close();
        isolate.kill(priority: Isolate.immediate);
        return null;
      }

      return _WorkerHandle(
        index: index,
        isolate: isolate,
        sendPort: ready['workerPort'] as SendPort,
        responsePort: responsePort,
        subscription: sub,
        inputHeight: ready['inputHeight'] as int,
        inputWidth: ready['inputWidth'] as int,
        embeddingSize: ready['embeddingSize'] as int,
      );
    } catch (e, st) {
      debugPrint('⚠️[FaceRecog] Worker[$index] spawn failed: $e\n$st');
      await sub?.cancel();
      responsePort?.close();
      isolate?.kill(priority: Isolate.immediate);
      return null;
    }
  }

  /// Caches registered SQLite profiles in memory as unit-normalized Float32 vectors.
  Future<void> updateCachedIdentities(List<RegisteredFace> faces) async {
    await ensureLoaded();
    final cached = faces.map((face) {
      final unitVecs = face.embeddings.map(_toUnitFloat32).toList();
      return _CachedIdentity(
        personId: face.personId,
        name: face.name,
        unitEmbeddings: unitVecs,
      );
    }).toList(growable: false);

    _cachedIdentities = cached;
    for (final w in _workers) {
      _pushIdentitiesToWorker(w, cached);
    }
  }

  void _pushIdentitiesToWorker(
    _WorkerHandle worker,
    List<_CachedIdentity> cached,
  ) {
    final serialized = cached
        .map(
          (id) => {
            'personId': id.personId,
            'name': id.name,
            'vecs': id.unitEmbeddings
                .map((v) => TransferableTypedData.fromList([v]))
                .toList(),
          },
        )
        .toList();
    worker.sendPort.send({'cmd': 'setIdentities', 'identities': serialized});
  }

  /// Dispatches one face ROI to the specified idle worker [workerIndex] and resolves
  /// independently as soon as preprocessing, inference, and comparison finish.
  Future<FaceRoiMatchResult> processSingleRoiOnWorker({
    required int workerIndex,
    required CameraFrameTransfer frameTransfer,
    required int uprightWidth,
    required int uprightHeight,
    required FaceRoiRequest roi,
  }) async {
    await ensureLoaded();

    if (_workers.isNotEmpty && workerIndex < _workers.length) {
      final worker = _workers[workerIndex];
      worker.isBusy = true;
      final reqId = _nextRequestId++;
      final completer = Completer<FaceRoiMatchResult>();
      _roiCompleters[reqId] = completer;

      try {
        final snap = frameTransfer.snapshot;
        worker.sendPort.send({
          'cmd': 'processSingleRoi',
          'reqId': reqId,
          'width': snap.width,
          'height': snap.height,
          'formatGroup': snap.formatGroup.index,
          'sensorOrientation': snap.sensorOrientation,
          'planeTransfers': snap.planeBytes
              .map((b) => TransferableTypedData.fromList([b]))
              .toList(growable: false),
          'rowStrides': snap.planeRowStrides,
          'pixelStrides': snap.planePixelStrides,
          'uprightWidth': uprightWidth,
          'uprightHeight': uprightHeight,
          'roi': [
            roi.trackingId,
            roi.boxLeft,
            roi.boxTop,
            roi.boxRight,
            roi.boxBottom,
          ],
        });
        return await completer.future;
      } finally {
        worker.isBusy = false;
      }
    }

    // Main-isolate fallback path.
    _fallbackBusy = true;
    try {
      final tStartUs = DateTime.now().microsecondsSinceEpoch;
      final rgbBuf =
          _fallbackRgbBytes ??= Uint8List(_inputWidth * _inputHeight * 3);
      final inputF32 =
          _fallbackInputFloat32 ??= Float32List(_inputHeight * _inputWidth * 3);
      final output2D =
          _fallbackOutput2D ??= [List<double>.filled(_embeddingSize, 0.0)];

      final cropSw = Stopwatch()..start();
      final bounds = ImageUtils.computeSquareCropBounds(
        boxLeft: roi.boxLeft,
        boxTop: roi.boxTop,
        boxRight: roi.boxRight,
        boxBottom: roi.boxBottom,
        uprightWidth: uprightWidth,
        uprightHeight: uprightHeight,
      );
      cropSw.stop();

      final convertSw = Stopwatch()..start();
      final ok = ImageUtils.extractRoiRgbIntoBuffer(
        frame: frameTransfer.snapshot,
        cropLeft: bounds[0],
        cropTop: bounds[1],
        cropRight: bounds[2],
        cropBottom: bounds[3],
        outRgbBytes: rgbBuf,
        outWidth: _inputWidth,
        outHeight: _inputHeight,
      );
      convertSw.stop();
      if (!ok) {
        throw StateError('ROI extraction failed for track ${roi.trackingId}');
      }

      final prepSw = Stopwatch()..start();
      ImageUtils.packRgbBytesIntoFloat32(
        rgbBytes: rgbBuf,
        outFloat32: inputF32,
        width: _inputWidth,
        height: _inputHeight,
      );
      prepSw.stop();
      final tPrepDoneUs = DateTime.now().microsecondsSinceEpoch;

      final inferSw = Stopwatch()..start();
      _fallbackInterpreter!.run(inputF32.buffer.asUint8List(), output2D);
      final liveUnit = _toUnitFloat32(output2D[0]);
      inferSw.stop();
      final tInferDoneUs = DateTime.now().microsecondsSinceEpoch;

      final cmpSw = Stopwatch()..start();
      final match = _matchUnitEmbedding(liveUnit, _cachedIdentities);
      cmpSw.stop();
      final tCmpDoneUs = DateTime.now().microsecondsSinceEpoch;

      return FaceRoiMatchResult(
        trackingId: roi.trackingId,
        isMatch: match.isMatch,
        matchedPersonId: match.personId,
        matchedName: match.name,
        similarity: match.similarity,
        margin: match.margin,
        cropUs: cropSw.elapsedMicroseconds,
        convertUs: convertSw.elapsedMicroseconds,
        preprocessUs: prepSw.elapsedMicroseconds,
        inferenceUs: inferSw.elapsedMicroseconds,
        compareUs: cmpSw.elapsedMicroseconds,
        workerStartEpochUs: tStartUs,
        workerPreprocessDoneEpochUs: tPrepDoneUs,
        workerInferenceDoneEpochUs: tInferDoneUs,
        workerCompareDoneEpochUs: tCmpDoneUs,
      );
    } finally {
      _fallbackBusy = false;
    }
  }

  /// Extracts an L2-normalized embedding from a pre-packed `[1, H, W, 3]` Float32 buffer.
  Future<List<double>> extractEmbeddingFromBuffer(Float32List inputBuffer) async {
    await ensureLoaded();

    if (_workers.isNotEmpty) {
      final worker = _workers.first;
      final reqId = _nextRequestId++;
      final completer = Completer<List<double>>();
      _embeddingCompleters[reqId] = completer;
      worker.sendPort.send({
        'cmd': 'extractBuffer',
        'reqId': reqId,
        'buffer': TransferableTypedData.fromList([inputBuffer]),
      });
      return completer.future;
    }

    final sw = Stopwatch()..start();
    final output2D =
        _fallbackOutput2D ??= [List<double>.filled(_embeddingSize, 0.0)];

    _fallbackInterpreter!.run(inputBuffer.buffer.asUint8List(), output2D);
    sw.stop();
    debugPrint('⏱️[FaceRecog] Inference: ${sw.elapsedMilliseconds}ms');

    return _l2Normalize(output2D[0]);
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

  /// Benchmarks 1-worker (2t, 4t) vs parallel 2/3/4-worker (1t each) configurations
  /// across CPU and XNNPACK for 1, 2, 3, 5, and 10 faces on the actual Android device.
  Future<List<BenchmarkEntry>> runArchitectureBenchmark() async {
    await ensureLoaded();
    final results = <BenchmarkEntry>[];
    final dummyInput = Float32List(_inputHeight * _inputWidth * 3);
    for (int i = 0; i < dummyInput.length; i++) {
      dummyInput[i] = ((i % 255) - 128.0) / 128.0;
    }

    final configs = [
      (name: '1x2t CPU', workers: 1, threads: 2, xnn: false),
      (name: '1x2t XNN', workers: 1, threads: 2, xnn: true),
      (name: '1x4t CPU', workers: 1, threads: 4, xnn: false),
      (name: '1x4t XNN', workers: 1, threads: 4, xnn: true),
      (name: '2x1t CPU', workers: 2, threads: 1, xnn: false),
      (name: '2x1t XNN', workers: 2, threads: 1, xnn: true),
      (name: '3x1t CPU', workers: 3, threads: 1, xnn: false),
      (name: '3x1t XNN', workers: 3, threads: 1, xnn: true),
      (name: '4x1t CPU', workers: 4, threads: 1, xnn: false),
      (name: '4x1t XNN', workers: 4, threads: 1, xnn: true),
    ];

    for (final cfg in configs) {
      final rssBefore = ProcessInfo.currentRss;
      final benchWorkers = <_WorkerHandle>[];
      try {
        for (int w = 0; w < cfg.workers; w++) {
          final handle = await _spawnWorker(
            index: 100 + w,
            numThreads: cfg.threads,
            useXnnPack: cfg.xnn,
          );
          if (handle != null) benchWorkers.add(handle);
        }
        if (benchWorkers.length != cfg.workers) {
          for (final w in benchWorkers) {
            await w.dispose();
          }
          continue;
        }

        // Warmup 1 pass on each worker.
        await Future.wait(
          benchWorkers.map((w) => _runDummyOnBenchWorker(w, dummyInput)),
        );
        final rssAfterWarmup = ProcessInfo.currentRss;
        final rssDeltaMb =
            (rssAfterWarmup - rssBefore) / (1024.0 * 1024.0);

        for (final faceCount in [1, 2, 3, 5, 10]) {
          final totalSw = Stopwatch()..start();
          double? firstMs;
          int nextFace = 0;
          final inferTimesUs = <int>[];

          Future<void> runWorkerLoop(_WorkerHandle w) async {
            while (true) {
              if (nextFace >= faceCount) break;
              nextFace++;
              final tUs = await _runDummyOnBenchWorker(w, dummyInput);
              inferTimesUs.add(tUs);
              firstMs ??= totalSw.elapsedMicroseconds / 1000.0;
            }
          }

          await Future.wait(benchWorkers.map(runWorkerLoop));
          totalSw.stop();

          final allMs = totalSw.elapsedMicroseconds / 1000.0;
          final avgInferMs = inferTimesUs.isEmpty
              ? 0.0
              : (inferTimesUs.reduce((a, b) => a + b) /
                      inferTimesUs.length) /
                  1000.0;

          final entry = BenchmarkEntry(
            configName: cfg.name,
            faceCount: faceCount,
            firstResultMs: firstMs ?? allMs,
            allResultsMs: allMs,
            avgInferenceMs: avgInferMs,
            rssDeltaMb: rssDeltaMb,
          );
          results.add(entry);
          debugPrint(
            '🧪[Bench ${cfg.name}] faces=$faceCount | '
            'first=${entry.firstResultMs.toStringAsFixed(1)}ms | '
            'all=${entry.allResultsMs.toStringAsFixed(1)}ms | '
            'avgInfer=${entry.avgInferenceMs.toStringAsFixed(1)}ms | '
            'rssDelta=${entry.rssDeltaMb.toStringAsFixed(1)}MB',
          );
        }
      } finally {
        for (final w in benchWorkers) {
          await w.dispose();
        }
      }
    }
    return results;
  }

  Future<int> _runDummyOnBenchWorker(
    _WorkerHandle worker,
    Float32List dummyInput,
  ) async {
    final reqId = _nextRequestId++;
    final completer = Completer<List<double>>();
    _embeddingCompleters[reqId] = completer;
    final sw = Stopwatch()..start();
    worker.sendPort.send({
      'cmd': 'extractBuffer',
      'reqId': reqId,
      'buffer': TransferableTypedData.fromList([dummyInput]),
    });
    await completer.future;
    sw.stop();
    return sw.elapsedMicroseconds;
  }

  /// Debug sanity check verifying that flat ByteBuffer input produces numerically
  /// equivalent embeddings (`maxAbsDiff < 1e-4`) to the previous nested List4D input.
  Future<double> verifyFlatInputEquivalence() async {
    await ensureLoaded();
    final sample = Float32List(_inputHeight * _inputWidth * 3);
    for (int i = 0; i < sample.length; i++) {
      sample[i] = ((i % 251) - 128.0) / 128.0;
    }

    final interp = await _createInterpreter(
      modelBytes: _modelBytes,
      numThreads: 2,
      useXnnPack: true,
    );
    try {
      final list4D = _allocateInput4D(_inputHeight, _inputWidth);
      ImageUtils.copyFloat32IntoTensor4D(
        buffer: sample,
        tensor4D: list4D,
        width: _inputWidth,
        height: _inputHeight,
      );
      final outList = [List<double>.filled(_embeddingSize, 0.0)];
      interp.run(list4D, outList);
      final refEmb = _l2Normalize(outList[0]);

      final outFlat = [List<double>.filled(_embeddingSize, 0.0)];
      interp.run(sample.buffer.asUint8List(), outFlat);
      final flatEmb = _l2Normalize(outFlat[0]);

      double maxDiff = 0.0;
      for (int i = 0; i < refEmb.length; i++) {
        final d = (refEmb[i] - flatEmb[i]).abs();
        if (d > maxDiff) maxDiff = d;
      }
      debugPrint(
        '🔬[FaceRecog Sanity] List4D vs FlatByteBuffer maxAbsDiff=${maxDiff.toStringAsExponential(3)} '
        '(pass=${maxDiff < 1e-4})',
      );
      return maxDiff;
    } finally {
      interp.close();
    }
  }

  static Future<Interpreter> _createInterpreter({
    Uint8List? modelBytes,
    required int numThreads,
    required bool useXnnPack,
  }) async {
    if (useXnnPack && Platform.isAndroid) {
      try {
        final options = InterpreterOptions()
          ..threads = numThreads
          ..addDelegate(XNNPackDelegate());
        return modelBytes != null
            ? Interpreter.fromBuffer(modelBytes, options: options)
            : await Interpreter.fromAsset(_modelAsset, options: options);
      } catch (e) {
        debugPrint(
          '⚠️[FaceRecog] XNNPACK delegate failed ($e), falling back to CPU ($numThreads threads).',
        );
      }
    }
    final cpuOptions = InterpreterOptions()..threads = numThreads;
    return modelBytes != null
        ? Interpreter.fromBuffer(modelBytes, options: cpuOptions)
        : await Interpreter.fromAsset(_modelAsset, options: cpuOptions);
  }

  static List<List<List<List<double>>>> _allocateInput4D(
    int height,
    int width,
  ) {
    return [
      List.generate(
        height,
        (_) => List.generate(
          width,
          (_) => List<double>.filled(3, 0.0),
          growable: false,
        ),
        growable: false,
      ),
    ];
  }

  static Float32List _toUnitFloat32(List<double> vector) {
    final out = Float32List(vector.length);
    double sumSq = 0.0;
    for (int i = 0; i < vector.length; i++) {
      final v = vector[i];
      sumSq += v * v;
    }
    final invNorm = sumSq > 0.0 ? 1.0 / math.sqrt(sumSq) : 1.0;
    for (int i = 0; i < vector.length; i++) {
      out[i] = vector[i] * invNorm;
    }
    return out;
  }

  static List<double> _l2Normalize(List<double> vector) {
    double sumSq = 0.0;
    for (final v in vector) {
      sumSq += v * v;
    }
    final norm = math.sqrt(sumSq);
    if (norm == 0.0) return List<double>.from(vector);
    return vector.map((v) => v / norm).toList(growable: false);
  }

  static ({
    bool isMatch,
    String? personId,
    String? name,
    double? similarity,
    double? margin,
  }) _matchUnitEmbedding(
    Float32List liveUnit,
    List<_CachedIdentity> identities,
  ) {
    if (identities.isEmpty) {
      return (
        isMatch: false,
        personId: null,
        name: null,
        similarity: null,
        margin: null,
      );
    }

    _CachedIdentity? bestIdentity;
    double bestSim = -1.0;
    double secondBestSim = -1.0;
    final len = liveUnit.length;

    for (final identity in identities) {
      double maxIndivSim = -1.0;
      for (final refUnit in identity.unitEmbeddings) {
        if (refUnit.length != len) continue;
        double dot = 0.0;
        for (int i = 0; i < len; i++) {
          dot += liveUnit[i] * refUnit[i];
        }
        if (dot > maxIndivSim) {
          maxIndivSim = dot;
        }
      }
      if (maxIndivSim > bestSim) {
        secondBestSim = bestSim;
        bestSim = maxIndivSim;
        bestIdentity = identity;
      } else if (maxIndivSim > secondBestSim) {
        secondBestSim = maxIndivSim;
      }
    }

    final double? margin = identities.length > 1 && secondBestSim > -1.0
        ? bestSim - secondBestSim
        : null;
    final passesThreshold = bestIdentity != null && bestSim >= matchThreshold;
    final passesMargin = matchMarginThreshold <= 0.0 ||
        margin == null ||
        margin >= matchMarginThreshold;
    final isMatch = passesThreshold && passesMargin;

    return (
      isMatch: isMatch,
      personId: isMatch ? bestIdentity.personId : null,
      name: isMatch ? bestIdentity.name : null,
      similarity: bestIdentity != null ? bestSim : null,
      margin: margin,
    );
  }

  @override
  void onClose() {
    for (final c in _embeddingCompleters.values) {
      if (!c.isCompleted) {
        c.completeError(StateError('FaceRecognitionService closed'));
      }
    }
    _embeddingCompleters.clear();
    for (final c in _roiCompleters.values) {
      if (!c.isCompleted) {
        c.completeError(StateError('FaceRecognitionService closed'));
      }
    }
    _roiCompleters.clear();
    for (final w in _workers) {
      w.dispose();
    }
    _workers.clear();
    _fallbackInterpreter?.close();
    super.onClose();
  }
}

/// Persistent worker isolate entry point owning 1 independent TFLite interpreter,
/// reusable flat Float32 input / List2D output tensors, reusable ROI RGB buffer, and cached identities.
@pragma('vm:entry-point')
Future<void> _workerEntryPoint(Map<String, dynamic> initMsg) async {
  final mainPort = initMsg['sendPort'] as SendPort;
  final modelBytes =
      (initMsg['modelBytes'] as TransferableTypedData).materialize().asUint8List();
  final numThreads = initMsg['numThreads'] as int;
  final useXnnPack = initMsg['useXnnPack'] as bool;

  final Interpreter interpreter;
  try {
    interpreter = await FaceRecognitionService._createInterpreter(
      modelBytes: modelBytes,
      numThreads: numThreads,
      useXnnPack: useXnnPack,
    );
  } catch (e) {
    mainPort.send({'type': 'ready', 'ok': false, 'error': e.toString()});
    return;
  }

  final inShape = interpreter.getInputTensor(0).shape;
  final outShape = interpreter.getOutputTensor(0).shape;
  final inH = inShape.length >= 4 ? inShape[1] : 112;
  final inW = inShape.length >= 4 ? inShape[2] : 112;
  final embSize = outShape.isNotEmpty ? outShape.last : 192;

  final reusableInputFloat32 = Float32List(inH * inW * 3);
  final reusableOutput2D = [List<double>.filled(embSize, 0.0)];
  final reusableRgbBytes = Uint8List(inW * inH * 3);
  List<_CachedIdentity> cachedIdentities = const [];

  final workerReceive = ReceivePort();
  mainPort.send({
    'type': 'ready',
    'ok': true,
    'workerPort': workerReceive.sendPort,
    'inputHeight': inH,
    'inputWidth': inW,
    'embeddingSize': embSize,
  });

  await for (final msg in workerReceive) {
    if (msg is! Map<String, dynamic>) continue;
    final cmd = msg['cmd'] as String?;

    if (cmd == 'setIdentities') {
      final rawList = msg['identities'] as List<dynamic>;
      cachedIdentities = rawList.map((entry) {
        final m = entry as Map<String, dynamic>;
        final vecs = (m['vecs'] as List<dynamic>)
            .map((t) => (t as TransferableTypedData).materialize().asFloat32List())
            .toList(growable: false);
        return _CachedIdentity(
          personId: (m['personId'] as String?) ?? '',
          name: m['name'] as String,
          unitEmbeddings: vecs,
        );
      }).toList(growable: false);
      continue;
    }

    if (cmd == 'extractBuffer') {
      final reqId = msg['reqId'] as int;
      try {
        final buffer =
            (msg['buffer'] as TransferableTypedData).materialize().asFloat32List();
        interpreter.run(buffer.buffer.asUint8List(), reusableOutput2D);
        final unit = FaceRecognitionService._toUnitFloat32(reusableOutput2D[0]);
        mainPort.send({
          'type': 'embedding',
          'reqId': reqId,
          'embedding': unit,
        });
      } catch (e) {
        mainPort.send({
          'type': 'embedding',
          'reqId': reqId,
          'error': e.toString(),
        });
      }
      continue;
    }

    if (cmd == 'processSingleRoi') {
      final reqId = msg['reqId'] as int;
      try {
        final tStartUs = DateTime.now().microsecondsSinceEpoch;
        final planeTransfers = msg['planeTransfers'] as List<dynamic>;
        final frame = RawCameraFrameSnapshot(
          width: msg['width'] as int,
          height: msg['height'] as int,
          formatGroup: ImageFormatGroup.values[msg['formatGroup'] as int],
          sensorOrientation: msg['sensorOrientation'] as int,
          planeBytes: planeTransfers
              .map((t) => (t as TransferableTypedData).materialize().asUint8List())
              .toList(growable: false),
          planeRowStrides: (msg['rowStrides'] as List<dynamic>).cast<int>(),
          planePixelStrides: (msg['pixelStrides'] as List<dynamic>).cast<int?>(),
        );
        final uprightW = msg['uprightWidth'] as int;
        final uprightH = msg['uprightHeight'] as int;
        final roi = msg['roi'] as List<dynamic>;
        final trackingId = (roi[0] as num).toInt();

        final cropSw = Stopwatch()..start();
        final bounds = ImageUtils.computeSquareCropBounds(
          boxLeft: (roi[1] as num).toDouble(),
          boxTop: (roi[2] as num).toDouble(),
          boxRight: (roi[3] as num).toDouble(),
          boxBottom: (roi[4] as num).toDouble(),
          uprightWidth: uprightW,
          uprightHeight: uprightH,
        );
        cropSw.stop();

        final convertSw = Stopwatch()..start();
        final ok = ImageUtils.extractRoiRgbIntoBuffer(
          frame: frame,
          cropLeft: bounds[0],
          cropTop: bounds[1],
          cropRight: bounds[2],
          cropBottom: bounds[3],
          outRgbBytes: reusableRgbBytes,
          outWidth: inW,
          outHeight: inH,
        );
        convertSw.stop();
        if (!ok) {
          throw StateError('ROI extraction failed for track $trackingId');
        }

        final prepSw = Stopwatch()..start();
        ImageUtils.packRgbBytesIntoFloat32(
          rgbBytes: reusableRgbBytes,
          outFloat32: reusableInputFloat32,
          width: inW,
          height: inH,
        );
        prepSw.stop();
        final tPrepDoneUs = DateTime.now().microsecondsSinceEpoch;

        final inferSw = Stopwatch()..start();
        interpreter.run(
          reusableInputFloat32.buffer.asUint8List(),
          reusableOutput2D,
        );
        final liveUnit =
            FaceRecognitionService._toUnitFloat32(reusableOutput2D[0]);
        inferSw.stop();
        final tInferDoneUs = DateTime.now().microsecondsSinceEpoch;

        final cmpSw = Stopwatch()..start();
        final match = FaceRecognitionService._matchUnitEmbedding(
          liveUnit,
          cachedIdentities,
        );
        cmpSw.stop();
        final tCmpDoneUs = DateTime.now().microsecondsSinceEpoch;

        mainPort.send({
          'type': 'roiResult',
          'reqId': reqId,
          'trackingId': trackingId,
          'isMatch': match.isMatch,
          'matchedPersonId': match.personId,
          'matchedName': match.name,
          'similarity': match.similarity,
          'margin': match.margin,
          'cropUs': cropSw.elapsedMicroseconds,
          'convertUs': convertSw.elapsedMicroseconds,
          'preprocessUs': prepSw.elapsedMicroseconds,
          'inferenceUs': inferSw.elapsedMicroseconds,
          'compareUs': cmpSw.elapsedMicroseconds,
          'workerStartUs': tStartUs,
          'workerPrepDoneUs': tPrepDoneUs,
          'workerInferDoneUs': tInferDoneUs,
          'workerCmpDoneUs': tCmpDoneUs,
        });
      } catch (e) {
        mainPort.send({
          'type': 'roiResult',
          'reqId': reqId,
          'error': e.toString(),
        });
      }
    }
  }
}
