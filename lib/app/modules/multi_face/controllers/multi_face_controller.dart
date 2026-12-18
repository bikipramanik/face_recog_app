import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:face_recog_app/app/core/utils/image_utils.dart';
import 'package:face_recog_app/app/modules/multi_face/models/tracked_face.dart';
import 'package:face_recog_app/app/modules/multi_face/services/face_tracking_service.dart';
import 'package:face_recog_app/app/services/face_detection_service.dart';
import 'package:face_recog_app/app/services/face_recognition_service.dart';
import 'package:face_recog_app/app/services/local_face_storage_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:image/image.dart' as img;

class OverlayRepaintNotifier extends ChangeNotifier {
  void trigger() => notifyListeners();
}

class _PendingFaceJob {
  final TrackedFace track;
  final CameraFrameTransfer frameTransfer;
  final int uprightWidth;
  final int uprightHeight;
  final int t1DetectedEpochUs;
  final int t2QueuedEpochUs;
  final int priority;
  final FaceRoiRequest roi;

  const _PendingFaceJob({
    required this.track,
    required this.frameTransfer,
    required this.uprightWidth,
    required this.uprightHeight,
    required this.t1DetectedEpochUs,
    required this.t2QueuedEpochUs,
    required this.priority,
    required this.roi,
  });
}

class MultiFaceController extends GetxController {
  CameraController? cameraController;
  List<CameraDescription> _cameras = [];
  int _selectedCameraIndex = 0;

  final isCameraInitialized = false.obs;
  final isFrontCamera = true.obs;
  final isScanning = false.obs;
  final isBenchmarking = false.obs;
  final isZoomed2x = false.obs;
  final canZoom2x = false.obs;
  final errorMessage = RxnString();

  final registeredCount = 0.obs;
  final statusBadgeText = 'Camera Ready'.obs;
  final chipSummaries = <FaceChipSummary>[].obs;

  /// Dedicated repaint trigger for `FaceOverlayPainter` so bounding boxes update
  /// without rebuilding the Scaffold or CameraPreview widgets.
  final overlayRepaint = OverlayRepaintNotifier();
  Size uprightImageSize = Size.zero;

  List<TrackedFace> get trackedFaces => _tracker.tracks;

  final _storage = Get.find<LocalFaceStorageService>();
  final _faceDetection = Get.find<FaceDetectionService>();
  final _faceRecognition = Get.find<FaceRecognitionService>();
  final _tracker = FaceTrackingService();

  // Configurable worker pool size (benchmark with the HUD speed button to tune).
  static const int _poolWorkerCount = 2;
  static const int _threadsPerWorker = 2;

  // Smart caching & backoff:
  // - Recognized faces stay cached while tracking holds (no periodic 10s refresh).
  // - Unknown faces retry with exponential backoff (2.5s -> 5s -> 10s) up to 4 attempts.
  static const int _baseUnknownRetryMs = 2500;
  static const int _maxUnknownAttempts = 4;
  static const double _autoZoomFaceSizePx = 80.0;

  double _minZoom = 1.0;
  double _maxZoom = 1.0;
  bool _autoZoomAttempted = false;

  // Independent non-blocking priority queue.
  final List<_PendingFaceJob> _pendingQueue = [];
  final Set<int> _queuedTrackingIds = {};

  bool _isStreaming = false;
  bool _isDetectingFrame = false;

  int _fpsFrameCount = 0;
  DateTime _fpsWindowStart = DateTime.now();
  String _lastMetrics = '';
  int _lastReportedFaceCount = -1;
  bool _lastReportedScanning = false;

  @override
  void onInit() {
    super.onInit();
    _initAll();
  }

  Future<void> _initAll() async {
    await Future.wait([
      _loadAndCacheRegisteredFaces(),
      _faceRecognition.acquirePoolWorkers(
        count: _poolWorkerCount,
        numThreadsPerWorker: _threadsPerWorker,
        useXnnPack: true,
      ),
    ]);
    if (kDebugMode) {
      unawaited(_faceRecognition.verifyFlatInputEquivalence());
    }
    await initCameras();
  }

  Future<void> _loadAndCacheRegisteredFaces() async {
    final dbSw = Stopwatch()..start();
    final faces = await _storage.getAllFaces();
    dbSw.stop();

    registeredCount.value = faces.length;
    await _faceRecognition.updateCachedIdentities(faces);
    debugPrint(
      '🗄️[MultiFace] SQLite loaded ${faces.length} profile(s) in ${dbSw.elapsedMilliseconds}ms '
      '(workers=${_faceRecognition.activeWorkerCount}, isolate=${_faceRecognition.isUsingWorkerIsolate})',
    );
  }

  /// Discovers available cameras, initializes the default lens, and starts live detection.
  Future<void> initCameras() async {
    isCameraInitialized.value = false;
    errorMessage.value = null;

    try {
      _cameras = await availableCameras();
      if (_cameras.isEmpty) {
        errorMessage.value = 'No cameras found on this device';
        return;
      }

      _selectedCameraIndex = _cameras.indexWhere(
        (cam) => cam.lensDirection == CameraLensDirection.front,
      );
      if (_selectedCameraIndex == -1) {
        _selectedCameraIndex = 0;
      }

      await _initializeController(_cameras[_selectedCameraIndex]);
      await startRecognitionStream();
    } catch (e) {
      debugPrint('❌[MultiFace] Failed to initialize camera: $e');
      errorMessage.value = 'Failed to initialize camera: $e';
    }
  }

  Future<void> _initializeController(CameraDescription description) async {
    // ResolutionPreset.medium keeps ML Kit fast (~35-60ms); 1x/2x zoom handles 1-2m faces.
    final controller = CameraController(
      description,
      ResolutionPreset.medium,
      enableAudio: false,
      imageFormatGroup: Platform.isAndroid
          ? ImageFormatGroup.nv21
          : ImageFormatGroup.bgra8888,
    );
    await controller.initialize();
    try {
      await controller.setFocusMode(FocusMode.auto);
    } catch (_) {}
    try {
      await controller.setExposureMode(ExposureMode.auto);
    } catch (_) {}
    try {
      _minZoom = await controller.getMinZoomLevel();
      _maxZoom = await controller.getMaxZoomLevel();
      canZoom2x.value = _maxZoom >= 1.5;
      isZoomed2x.value = false;
      _autoZoomAttempted = false;
    } catch (_) {
      _minZoom = 1.0;
      _maxZoom = 1.0;
      canZoom2x.value = false;
    }

    cameraController = controller;
    isFrontCamera.value =
        description.lensDirection == CameraLensDirection.front;
    isCameraInitialized.value = true;
  }

  /// Toggles camera zoom between 1.0x and 2.0x (clamped to device bounds).
  Future<void> toggleZoom() async {
    final cam = cameraController;
    if (cam == null || !cam.value.isInitialized || !canZoom2x.value) return;
    final target = isZoomed2x.value ? 1.0 : 2.0;
    await _applyZoom(target);
  }

  Future<void> _applyZoom(double targetZoom) async {
    final cam = cameraController;
    if (cam == null || !cam.value.isInitialized) return;
    final clamped = targetZoom.clamp(_minZoom, _maxZoom).toDouble();
    try {
      await cam.setZoomLevel(clamped);
      isZoomed2x.value = clamped > 1.25;
      debugPrint('🔍[MultiFace] Zoom set to ${clamped.toStringAsFixed(1)}x');
    } catch (e) {
      debugPrint('⚠️[MultiFace] setZoomLevel($clamped) failed: $e');
    }
  }

  Future<void> _resetZoomSafely() async {
    if (!isZoomed2x.value) return;
    await _applyZoom(1.0);
  }

  /// Starts the live camera image stream for real-time multi-face detection & recognition.
  Future<void> startRecognitionStream() async {
    final cam = cameraController;
    if (cam == null || !cam.value.isInitialized || _isStreaming) return;

    _isStreaming = true;
    isScanning.value = true;
    _fpsWindowStart = DateTime.now();
    _fpsFrameCount = 0;
    _updateStatusBadge(force: true);

    await cam.startImageStream(_onCameraFrame);
    debugPrint('▶️[MultiFace] Live detection stream started.');
  }

  /// Stops the live camera image stream and clears active overlays and queued jobs.
  Future<void> stopRecognitionStream() async {
    await _resetZoomSafely();
    final cam = cameraController;
    if (cam != null && _isStreaming) {
      try {
        await cam.stopImageStream();
      } catch (e) {
        debugPrint('⚠️[MultiFace] stopImageStream error: $e');
      }
    }
    _isStreaming = false;
    isScanning.value = false;
    _pendingQueue.clear();
    _queuedTrackingIds.clear();
    _tracker.clear();
    chipSummaries.clear();
    overlayRepaint.trigger();
    _updateStatusBadge(force: true);
  }

  /// Cycles between front and rear cameras cleanly.
  Future<void> switchCamera() async {
    if (_cameras.length < 2) {
      Get.snackbar(
        'Camera',
        'Only one camera detected on this device',
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.black87,
        colorText: Colors.white,
        margin: const EdgeInsets.all(12),
      );
      return;
    }

    final shouldResume = isScanning.value;
    await _resetZoomSafely();
    await stopRecognitionStream();
    isCameraInitialized.value = false;
    errorMessage.value = null;
    _selectedCameraIndex = (_selectedCameraIndex + 1) % _cameras.length;

    try {
      await cameraController?.dispose();
      cameraController = null;
      await _initializeController(_cameras[_selectedCameraIndex]);
      if (shouldResume) {
        await startRecognitionStream();
      }
    } catch (e) {
      errorMessage.value = 'Failed to switch camera: $e';
    }
  }

  Future<void> toggleScanning() async {
    if (!isCameraInitialized.value) return;
    if (isScanning.value) {
      await stopRecognitionStream();
    } else {
      await startRecognitionStream();
    }
  }

  /// Runs the multi-architecture & thread benchmark on this physical device and returns
  /// a formatted summary report.
  Future<String> runBenchmark() async {
    if (isBenchmarking.value) return 'Benchmark already running...';
    isBenchmarking.value = true;
    final wasScanning = isScanning.value;
    if (wasScanning) {
      await stopRecognitionStream();
    }

    try {
      final entries = await _faceRecognition.runArchitectureBenchmark();
      final sb = StringBuffer();
      sb.writeln('Config | Faces | First(ms) | All(ms) | AvgInfer(ms) | RSS+(MB)');
      sb.writeln('---|---|---|---|---|---');
      for (final e in entries) {
        sb.writeln(
          '${e.configName} | ${e.faceCount} | '
          '${e.firstResultMs.toStringAsFixed(1)} | '
          '${e.allResultsMs.toStringAsFixed(1)} | '
          '${e.avgInferenceMs.toStringAsFixed(1)} | '
          '${e.rssDeltaMb.toStringAsFixed(1)}',
        );
      }
      final report = sb.toString();
      debugPrint('📊[MultiFace Benchmark Report]\n$report');
      return report;
    } finally {
      isBenchmarking.value = false;
      if (wasScanning && isCameraInitialized.value) {
        await startRecognitionStream();
      }
    }
  }

  /// Debug-only diagnostic comparing embeddings from:
  /// (a) registration path (JPEG decode + accurate detector + cropSquareFace), and
  /// (b) live multi-face path (medium-res NV21 + fast multi-face detector + ROI NV21 extractor).
  Future<String> runPipelineGapDiagnostic() async {
    if (!kDebugMode) return 'Debug only';
    final faces = await _storage.getAllFaces();
    if (faces.isEmpty) {
      return 'No registered faces in SQLite to test.';
    }
    final target = faces.first;
    final photoFile = File(target.photoPath);
    if (!await photoFile.exists()) {
      return 'Stored photo not found: ${target.photoPath}';
    }

    await _faceRecognition.ensureLoaded();

    // (a) Registration path
    final accFaces = await _faceDetection.detectFromFile(target.photoPath);
    if (accFaces.isEmpty) {
      return 'Accurate detector found no face in ${target.photoPath}';
    }
    final prepared = await ImageUtils.prepareFaceFromFile(
      imagePath: target.photoPath,
      faceBox: accFaces.first.boundingBox,
      recognitionWidth: _faceRecognition.inputWidth,
      recognitionHeight: _faceRecognition.inputHeight,
    );
    if (prepared == null) {
      return 'Failed to prepare registration tensor from ${target.photoPath}';
    }
    final regEmb = await _faceRecognition.extractEmbeddingFromBuffer(
      prepared.recognitionInput,
    );

    // (b) Simulated live NV21 medium-resolution path
    final rawBytes = await photoFile.readAsBytes();
    final decoded = img.decodeImage(rawBytes);
    if (decoded == null) {
      return 'Could not decode JPEG for NV21 simulation.';
    }
    final oriented = img.bakeOrientation(decoded);
    const medW = 480;
    final medH =
        ((oriented.height * medW / oriented.width).round() ~/ 2) * 2;
    final resized = img.copyResize(
      oriented,
      width: medW,
      height: medH.clamp(2, 1920),
      interpolation: img.Interpolation.linear,
    );
    final nv21 = ImageUtils.rgbImageToNv21Bytes(resized);

    final inputImage = InputImage.fromBytes(
      bytes: nv21,
      metadata: InputImageMetadata(
        size: Size(resized.width.toDouble(), resized.height.toDouble()),
        rotation: InputImageRotation.rotation0deg,
        format: InputImageFormat.nv21,
        bytesPerRow: resized.width,
      ),
    );
    final liveFaces =
        await _faceDetection.detectMultiFacesFromInputImage(inputImage);
    if (liveFaces.isEmpty) {
      return 'Multi-face fast detector found no face in ${resized.width}x${resized.height} NV21 frame.';
    }

    final snapshot = RawCameraFrameSnapshot(
      width: resized.width,
      height: resized.height,
      formatGroup: ImageFormatGroup.nv21,
      sensorOrientation: 0,
      planeBytes: [nv21],
      planeRowStrides: [resized.width],
      planePixelStrides: [1],
    );
    final box = liveFaces.first.boundingBox;
    final bounds = ImageUtils.computeSquareCropBounds(
      boxLeft: box.left,
      boxTop: box.top,
      boxRight: box.right,
      boxBottom: box.bottom,
      uprightWidth: resized.width,
      uprightHeight: resized.height,
    );
    final inW = _faceRecognition.inputWidth;
    final inH = _faceRecognition.inputHeight;
    final rgbBuf = Uint8List(inW * inH * 3);
    ImageUtils.extractRoiRgbIntoBuffer(
      frame: snapshot,
      cropLeft: bounds[0],
      cropTop: bounds[1],
      cropRight: bounds[2],
      cropBottom: bounds[3],
      outRgbBytes: rgbBuf,
      outWidth: inW,
      outHeight: inH,
    );
    final liveFloat32 = Float32List(inW * inH * 3);
    ImageUtils.packRgbBytesIntoFloat32(
      rgbBytes: rgbBuf,
      outFloat32: liveFloat32,
      width: inW,
      height: inH,
    );
    final liveEmb =
        await _faceRecognition.extractEmbeddingFromBuffer(liveFloat32);

    final regVsLive = _faceRecognition.cosineSimilarity(regEmb, liveEmb);
    double regBestStored = -1.0;
    double liveBestStored = -1.0;
    for (final stored in target.embeddings) {
      final s1 = _faceRecognition.cosineSimilarity(regEmb, stored);
      if (s1 > regBestStored) regBestStored = s1;
      final s2 = _faceRecognition.cosineSimilarity(liveEmb, stored);
      if (s2 > liveBestStored) liveBestStored = s2;
    }

    final summary = 'Person: ${target.name} (${target.personId})\n'
        'NV21 Frame: ${resized.width}x${resized.height}\n'
        'Reg vs Live NV21 sim: ${regVsLive.toStringAsFixed(4)}\n'
        'Reg vs Stored best:   ${regBestStored.toStringAsFixed(4)}\n'
        'Live vs Stored best:  ${liveBestStored.toStringAsFixed(4)}';
    debugPrint('🔬[PipelineGapDiag]\n$summary');
    return summary;
  }

  Future<void> _onCameraFrame(CameraImage image) async {
    if (!_isStreaming || _isDetectingFrame) return;

    final cam = cameraController;
    if (cam == null || !cam.value.isInitialized) return;

    _isDetectingFrame = true;
    final frameSw = Stopwatch()..start();

    try {
      final inputImage = ImageUtils.cameraImageToInputImage(
        image,
        cam.description,
      );
      if (inputImage == null) return;

      final imgSize = ImageUtils.uprightImageSize(image, cam.description);
      if (uprightImageSize != imgSize) {
        uprightImageSize = imgSize;
      }

      final detectSw = Stopwatch()..start();
      final detectedFaces =
          await _faceDetection.detectMultiFacesFromInputImage(inputImage);
      detectSw.stop();

      final now = DateTime.now();
      final tracksChanged = _tracker.updateTracks(detectedFaces, now);
      overlayRepaint.trigger();

      if (tracksChanged) {
        _syncChipSummaries();
        _updateStatusBadge();
      }

      // Enqueue any faces that need recognition (never blocks detection).
      if (_tracker.tracks.isNotEmpty) {
        _enqueueNeededFaces(
          image: image,
          camera: cam.description,
          uprightSize: imgSize,
          now: now,
        );
      }

      frameSw.stop();
      _recordDetectionFps(
        now: now,
        detectMs: detectSw.elapsedMilliseconds,
        frameMs: frameSw.elapsedMilliseconds,
      );
    } catch (e) {
      debugPrint('⚠️[MultiFace] Frame detection error: $e');
    } finally {
      _isDetectingFrame = false;
    }
  }

  void _enqueueNeededFaces({
    required CameraImage image,
    required CameraDescription camera,
    required Size uprightSize,
    required DateTime now,
  }) {
    final needed = <TrackedFace>[];
    for (final t in _tracker.tracks) {
      if (t.isProcessing || _queuedTrackingIds.contains(t.trackingId)) continue;

      if (t.needsReRecognition ||
          t.status == FaceRecognitionStatus.recognizing ||
          t.lastRecognizedAt == null) {
        needed.add(t);
        continue;
      }

      // Recognized faces stay cached while tracking holds (no periodic 10s refresh).
      if (t.status == FaceRecognitionStatus.recognized) {
        continue;
      }

      // Unknown faces retry with exponential backoff up to _maxUnknownAttempts.
      if (t.status == FaceRecognitionStatus.notRegistered &&
          t.recognitionAttempts < _maxUnknownAttempts) {
        final shift = (t.recognitionAttempts - 1).clamp(0, 2);
        final backoffMs = _baseUnknownRetryMs * (1 << shift);
        if (now.difference(t.lastRecognizedAt!).inMilliseconds >= backoffMs) {
          needed.add(t);
        }
      }
    }

    if (needed.isEmpty) return;

    // Snapshot the frame bytes ONCE for all faces queued from this detection frame.
    final transfer = CameraFrameTransfer.capture(image, camera);
    final t2QueuedUs = DateTime.now().microsecondsSinceEpoch;
    final upW = uprightSize.width.round();
    final upH = uprightSize.height.round();

    for (final track in needed) {
      track.needsReRecognition = false;
      _queuedTrackingIds.add(track.trackingId);
      _pendingQueue.add(
        _PendingFaceJob(
          track: track,
          frameTransfer: transfer,
          uprightWidth: upW,
          uprightHeight: upH,
          t1DetectedEpochUs: track.lastDetectedEpochUs,
          t2QueuedEpochUs: t2QueuedUs,
          priority: _priorityForTrack(track),
          roi: FaceRoiRequest(
            trackingId: track.trackingId,
            boxLeft: track.boundingBox.left,
            boxTop: track.boundingBox.top,
            boxRight: track.boundingBox.right,
            boxBottom: track.boundingBox.bottom,
          ),
        ),
      );
    }

    _pumpQueue();
  }

  int _priorityForTrack(TrackedFace t) {
    if (t.status == FaceRecognitionStatus.recognizing ||
        t.lastRecognizedAt == null) {
      return 0;
    }
    if (t.needsReRecognition) return 1;
    if (t.status == FaceRecognitionStatus.notRegistered) return 2;
    return 3;
  }

  void _pumpQueue() {
    while (_pendingQueue.isNotEmpty && _isStreaming) {
      final workerIdx = _faceRecognition.findIdleWorkerIndex();
      if (workerIdx == null) break;

      // Sort by highest priority, then oldest detection timestamp.
      _pendingQueue.sort((a, b) {
        if (a.priority != b.priority) return a.priority.compareTo(b.priority);
        return a.t1DetectedEpochUs.compareTo(b.t1DetectedEpochUs);
      });

      final job = _pendingQueue.removeAt(0);
      _queuedTrackingIds.remove(job.track.trackingId);

      // Cancel stale job immediately if face already disappeared from tracker.
      final stillTracked = _tracker.tracks.any(
        (t) => t.trackingId == job.track.trackingId,
      );
      if (!stillTracked) continue;

      final t3WorkerAssignedUs = DateTime.now().microsecondsSinceEpoch;
      job.track.isProcessing = true;
      _runJobOnWorker(workerIdx, job, t3WorkerAssignedUs);
    }
  }

  Future<void> _runJobOnWorker(
    int workerIdx,
    _PendingFaceJob job,
    int t3WorkerAssignedUs,
  ) async {
    try {
      final res = await _faceRecognition.processSingleRoiOnWorker(
        workerIndex: workerIdx,
        frameTransfer: job.frameTransfer,
        uprightWidth: job.uprightWidth,
        uprightHeight: job.uprightHeight,
        roi: job.roi,
      );
      final t8MainReceivedUs = DateTime.now().microsecondsSinceEpoch;

      if (!_isStreaming) return;

      // Discard result if face already left the frame while worker was busy.
      final stillTracked = _tracker.tracks.any(
        (t) => t.trackingId == job.track.trackingId,
      );
      if (!stillTracked) return;

      final track = job.track;
      if (track.needsReRecognition) {
        track.status = FaceRecognitionStatus.recognizing;
        track.matchedPersonId = null;
        track.name = null;
        track.similarity = null;
      } else {
        track.lastRecognizedAt = DateTime.now();
        track.lastRecognizedYaw = track.headYaw;
        track.similarity = res.similarity;
        track.recognitionAttempts++;
        if (res.isMatch &&
            res.matchedName != null &&
            res.matchedPersonId != null) {
          // B4: Ensure one identity per frame — only the highest-scoring track keeps the label.
          TrackedFace? duplicateTrack;
          for (final other in _tracker.tracks) {
            if (other.trackingId != track.trackingId &&
                other.status == FaceRecognitionStatus.recognized &&
                other.matchedPersonId == res.matchedPersonId) {
              duplicateTrack = other;
              break;
            }
          }

          if (duplicateTrack != null) {
            final newSim = res.similarity ?? -1.0;
            final oldSim = duplicateTrack.similarity ?? -1.0;
            if (newSim > oldSim) {
              duplicateTrack.status = FaceRecognitionStatus.recognizing;
              duplicateTrack.matchedPersonId = null;
              duplicateTrack.name = null;
              duplicateTrack.similarity = null;
              duplicateTrack.recognitionAttempts = 0;
              duplicateTrack.needsReRecognition = true;

              track.status = FaceRecognitionStatus.recognized;
              track.matchedPersonId = res.matchedPersonId;
              track.name = res.matchedName;
            } else {
              track.status = FaceRecognitionStatus.recognizing;
              track.matchedPersonId = null;
              track.name = null;
              track.similarity = null;
              track.needsReRecognition = true;
            }
          } else {
            track.status = FaceRecognitionStatus.recognized;
            track.matchedPersonId = res.matchedPersonId;
            track.name = res.matchedName;
          }
        } else {
          track.status = FaceRecognitionStatus.notRegistered;
          track.matchedPersonId = null;
          track.name = null;
          _maybeAutoZoomForDistantFaces();
        }
      }

      overlayRepaint.trigger();
      _syncChipSummaries();

      // Measure t9 (visible on screen) on the actual Flutter frame paint callback.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final t9VisibleUs = DateTime.now().microsecondsSinceEpoch;
        _logFaceLifecycle(
          track: track,
          workerIdx: workerIdx,
          res: res,
          t1DetectedUs: job.t1DetectedEpochUs,
          t2QueuedUs: job.t2QueuedEpochUs,
          t3WorkerAssignedUs: t3WorkerAssignedUs,
          t8MainReceivedUs: t8MainReceivedUs,
          t9VisibleUs: t9VisibleUs,
          copyUs: job.frameTransfer.copyUs,
        );
      });
    } catch (e) {
      debugPrint('⚠️[MultiFace] Worker[$workerIdx] job error: $e');
    } finally {
      job.track.isProcessing = false;
      _pumpQueue();
    }
  }

  void _logFaceLifecycle({
    required TrackedFace track,
    required int workerIdx,
    required FaceRoiMatchResult res,
    required int t1DetectedUs,
    required int t2QueuedUs,
    required int t3WorkerAssignedUs,
    required int t8MainReceivedUs,
    required int t9VisibleUs,
    required int copyUs,
  }) {
    final queueWaitMs = ((t3WorkerAssignedUs - t2QueuedUs) / 1000.0).toStringAsFixed(1);
    final dispatchMs = ((res.workerStartEpochUs - t3WorkerAssignedUs) / 1000.0).toStringAsFixed(1);
    final prepMs = ((res.cropUs + res.convertUs + res.preprocessUs) / 1000.0).toStringAsFixed(2);
    final cropMs = (res.cropUs / 1000.0).toStringAsFixed(2);
    final convMs = (res.convertUs / 1000.0).toStringAsFixed(2);
    final packMs = (res.preprocessUs / 1000.0).toStringAsFixed(2);
    final inferMs = (res.inferenceUs / 1000.0).toStringAsFixed(1);
    final cmpMs = (res.compareUs / 1000.0).toStringAsFixed(3);
    final deliverMs = ((t8MainReceivedUs - res.workerCompareDoneEpochUs) / 1000.0).toStringAsFixed(1);
    final uiPaintMs = ((t9VisibleUs - t8MainReceivedUs) / 1000.0).toStringAsFixed(1);
    final totalMs = ((t9VisibleUs - t1DetectedUs) / 1000.0).toStringAsFixed(1);

    debugPrint(
      '📈[Lifecycle #${track.trackingId}] ${track.displayLabel} '
      '(sim=${res.similarity?.toStringAsFixed(3) ?? "n/a"}, '
      'margin=${res.margin?.toStringAsFixed(3) ?? "n/a"}, w=$workerIdx) | '
      'copy=${(copyUs / 1000.0).toStringAsFixed(1)}ms | '
      'queueWait=${queueWaitMs}ms | dispatch=${dispatchMs}ms | '
      'prep=${prepMs}ms (crop=$cropMs+conv=$convMs+pack=$packMs) | '
      'infer=${inferMs}ms | cmp=${cmpMs}ms | '
      'deliver=${deliverMs}ms | uiPaint=${uiPaintMs}ms | '
      'TOTAL=${totalMs}ms',
    );
  }

  void _maybeAutoZoomForDistantFaces() {
    if (!canZoom2x.value || isZoomed2x.value || _autoZoomAttempted) return;
    final tracks = _tracker.tracks;
    if (tracks.isEmpty) return;

    // Only auto-zoom when ALL visible faces are small (< 80px) so close faces aren't cropped.
    final allSmall = tracks.every(
      (t) =>
          t.boundingBox.width < _autoZoomFaceSizePx &&
          t.boundingBox.height < _autoZoomFaceSizePx,
    );
    if (!allSmall) return;

    _autoZoomAttempted = true;
    for (final t in tracks) {
      if (t.status == FaceRecognitionStatus.notRegistered) {
        t.needsReRecognition = true;
      }
    }
    _applyZoom(2.0);
  }

  void _syncChipSummaries() {
    final next = _tracker.tracks
        .map(
          (t) => FaceChipSummary(
            trackingId: t.trackingId,
            status: t.status,
            label: t.displayLabel,
          ),
        )
        .toList(growable: false);
    if (!listEquals(chipSummaries, next)) {
      chipSummaries.assignAll(next);
    }
  }

  void _recordDetectionFps({
    required DateTime now,
    required int detectMs,
    required int frameMs,
  }) {
    _fpsFrameCount++;
    final elapsedMs = now.difference(_fpsWindowStart).inMilliseconds;
    if (elapsedMs >= 1000) {
      final fps = (_fpsFrameCount * 1000 / elapsedMs).toStringAsFixed(1);
      _lastMetrics = '$fps FPS • ${detectMs}ms detect (${frameMs}ms frame)';
      _fpsFrameCount = 0;
      _fpsWindowStart = now;
      _updateStatusBadge(force: true);
    }
  }

  void _updateStatusBadge({bool force = false}) {
    final faceCount = _tracker.tracks.length;
    if (!force &&
        faceCount == _lastReportedFaceCount &&
        _isStreaming == _lastReportedScanning) {
      return;
    }
    _lastReportedFaceCount = faceCount;
    _lastReportedScanning = _isStreaming;

    final workerTag = _faceRecognition.isUsingWorkerIsolate
        ? 'W:${_faceRecognition.activeWorkerCount}'
        : 'MAIN-FALLBACK';
    final label = !_isStreaming
        ? 'Paused • $workerTag'
        : faceCount == 0
            ? 'Scanning • $workerTag'
            : '$faceCount face${faceCount == 1 ? '' : 's'} • $workerTag';
    statusBadgeText.value =
        _lastMetrics.isNotEmpty && _isStreaming ? '$label • $_lastMetrics' : label;
  }

  @override
  void onClose() {
    stopRecognitionStream();
    overlayRepaint.dispose();
    cameraController?.dispose();
    _faceRecognition.releaseExtraPoolWorkers();
    super.onClose();
  }
}
