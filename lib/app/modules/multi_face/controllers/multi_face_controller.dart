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

  // Parallel worker pool configuration (2 workers x 2 threads each = 4 threads total).
  static const int _poolWorkerCount = 2;
  static const int _threadsPerWorker = 2;

  // Smart caching intervals:
  static const Duration _unknownReCheckInterval = Duration(milliseconds: 2500);
  static const Duration _recognizedRefreshInterval = Duration(seconds: 10);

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
    // ResolutionPreset.high (~720p) gives ~70-120px face width at 1-2m distance
    // so MobileFaceNet receives crisp crops instead of blurry upscaled blobs.
    final controller = CameraController(
      description,
      ResolutionPreset.high,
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

    cameraController = controller;
    isFrontCamera.value =
        description.lensDirection == CameraLensDirection.front;
    isCameraInitialized.value = true;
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

      final age = now.difference(t.lastRecognizedAt!);
      if (t.status == FaceRecognitionStatus.notRegistered &&
          age >= _unknownReCheckInterval) {
        needed.add(t);
      } else if (t.status == FaceRecognitionStatus.recognized &&
          age >= _recognizedRefreshInterval) {
        needed.add(t);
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
        track.name = null;
        track.similarity = null;
      } else {
        track.lastRecognizedAt = DateTime.now();
        track.lastRecognizedYaw = track.headYaw;
        track.similarity = res.similarity;
        if (res.isMatch && res.matchedName != null) {
          track.status = FaceRecognitionStatus.recognized;
          track.name = res.matchedName;
        } else {
          track.status = FaceRecognitionStatus.notRegistered;
          track.name = null;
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
      '(sim=${res.similarity?.toStringAsFixed(3) ?? "n/a"}, w=$workerIdx) | '
      'copy=${(copyUs / 1000.0).toStringAsFixed(1)}ms | '
      'queueWait=${queueWaitMs}ms | dispatch=${dispatchMs}ms | '
      'prep=${prepMs}ms (crop=$cropMs+conv=$convMs+pack=$packMs) | '
      'infer=${inferMs}ms | cmp=${cmpMs}ms | '
      'deliver=${deliverMs}ms | uiPaint=${uiPaintMs}ms | '
      'TOTAL=${totalMs}ms',
    );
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

    final label = !_isStreaming
        ? 'Paused'
        : faceCount == 0
            ? 'Scanning • No faces'
            : '$faceCount face${faceCount == 1 ? '' : 's'} detected';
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
