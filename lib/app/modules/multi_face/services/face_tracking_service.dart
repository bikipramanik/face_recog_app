import 'dart:math' as math;
import 'dart:ui';

import 'package:face_recog_app/app/modules/multi_face/models/tracked_face.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';

/// Lightweight on-device multi-face tracker combining ML Kit tracking IDs and
/// bounding-box IoU, with crossing-path uncertainty detection and grace-period cleanup.
class FaceTrackingService {
  static const double _minMatchIoU = 0.22;
  static const double _crossingIoUThreshold = 0.22;
  static const double _uncertainIoUThreshold = 0.16;
  static const double _boxSmoothingAlpha = 0.72;
  static const Duration _gracePeriod = Duration(milliseconds: 450);

  int _nextTrackingId = 1;
  final List<TrackedFace> _tracks = [];

  List<TrackedFace> get tracks => _tracks;

  void clear() {
    _tracks.clear();
  }

  /// Updates active tracks in-place from [detectedFaces] and returns whether the
  /// set of tracks or any track recognition status changed.
  bool updateTracks(List<Face> detectedFaces, DateTime now) {
    final nowEpochUs = now.microsecondsSinceEpoch;
    final prevCount = _tracks.length;
    final matchedTrackIndices = <int>{};
    final activeTracksInFrame = <TrackedFace>[];
    bool statusChanged = false;

    for (final face in detectedFaces) {
      final rawBox = face.boundingBox;
      int? matchedIdx;
      double bestIoU = 0.0;

      // 1. Prefer ML Kit trackingId when box continuity holds (handles fast movement).
      if (face.trackingId != null) {
        for (int i = 0; i < _tracks.length; i++) {
          if (matchedTrackIndices.contains(i)) continue;
          final candidate = _tracks[i];
          if (candidate.mlKitTrackingId == face.trackingId) {
            final iou = computeIoU(candidate.boundingBox, rawBox);
            final centerDist =
                (candidate.boundingBox.center - rawBox.center).distance;
            final maxShift = math.max(candidate.boundingBox.width, rawBox.width) * 0.85;
            if (iou >= 0.12 || centerDist <= maxShift) {
              matchedIdx = i;
              bestIoU = iou;
              break;
            }
          }
        }
      }

      // 2. Fallback to highest IoU match among remaining unmatched tracks.
      if (matchedIdx == null) {
        for (int i = 0; i < _tracks.length; i++) {
          if (matchedTrackIndices.contains(i)) continue;
          final iou = computeIoU(_tracks[i].boundingBox, rawBox);
          if (iou >= _minMatchIoU && iou > bestIoU) {
            bestIoU = iou;
            matchedIdx = i;
          }
        }
      }

      if (matchedIdx != null) {
        matchedTrackIndices.add(matchedIdx);
        final track = _tracks[matchedIdx];
        final mlKitIdMatched = face.trackingId != null &&
            track.mlKitTrackingId == face.trackingId;
        final mlKitIdChanged = face.trackingId != null &&
            track.mlKitTrackingId != null &&
            track.mlKitTrackingId != face.trackingId;

        track.mlKitTrackingId = face.trackingId ?? track.mlKitTrackingId;
        track.boundingBox = _lerpRect(
          track.boundingBox,
          rawBox,
          _boxSmoothingAlpha,
        );
        track.headYaw = face.headEulerAngleY;
        track.lastSeenAt = now;
        if (track.status == FaceRecognitionStatus.recognizing &&
            track.lastRecognizedAt == null &&
            !track.isProcessing) {
          track.lastDetectedEpochUs = nowEpochUs;
        }

        // Only invalidate when tracking genuinely jumped without ML Kit continuity.
        if ((!mlKitIdMatched && bestIoU < _uncertainIoUThreshold) ||
            mlKitIdChanged) {
          if (_invalidateRecognition(track)) {
            track.lastDetectedEpochUs = nowEpochUs;
            statusChanged = true;
          }
        } else if (track.status == FaceRecognitionStatus.notRegistered &&
            !track.isProcessing &&
            (track.lastRecognizedYaw ?? 0).abs() > 18 &&
            (face.headEulerAngleY ?? 99).abs() <= 14) {
          // Face turned toward camera after failing while angled -> re-check promptly.
          track.needsReRecognition = true;
          track.lastDetectedEpochUs = nowEpochUs;
        }

        activeTracksInFrame.add(track);
      } else {
        final newTrack = TrackedFace(
          trackingId: _nextTrackingId++,
          firstSeenAt: now,
          firstSeenEpochUs: nowEpochUs,
          lastDetectedEpochUs: nowEpochUs,
          mlKitTrackingId: face.trackingId,
          boundingBox: rawBox,
          headYaw: face.headEulerAngleY,
          lastSeenAt: now,
        );
        _tracks.add(newTrack);
        activeTracksInFrame.add(newTrack);
      }
    }

    // 3. Crossing-path guard (skip pairwise loop when <= 1 face).
    if (activeTracksInFrame.length > 1) {
      for (int i = 0; i < activeTracksInFrame.length; i++) {
        for (int j = i + 1; j < activeTracksInFrame.length; j++) {
          final a = activeTracksInFrame[i];
          final b = activeTracksInFrame[j];
          if (_boxesOverlapQuick(a.boundingBox, b.boundingBox) &&
              computeIoU(a.boundingBox, b.boundingBox) >
                  _crossingIoUThreshold) {
            if (_invalidateRecognition(a)) statusChanged = true;
            if (_invalidateRecognition(b)) statusChanged = true;
          }
        }
      }
    }

    // 4. Remove tracks missing past the grace period.
    _tracks.removeWhere(
      (track) => now.difference(track.lastSeenAt) > _gracePeriod,
    );

    return statusChanged ||
        _tracks.length != prevCount ||
        matchedTrackIndices.length != prevCount;
  }

  bool _invalidateRecognition(TrackedFace track) {
    if (track.isProcessing) {
      track.needsReRecognition = true;
      return false;
    }
    final changed = track.status != FaceRecognitionStatus.recognizing ||
        track.name != null;
    track.status = FaceRecognitionStatus.recognizing;
    track.matchedPersonId = null;
    track.name = null;
    track.similarity = null;
    track.recognitionAttempts = 0;
    track.needsReRecognition = true;
    return changed;
  }

  static bool _boxesOverlapQuick(Rect a, Rect b) {
    return a.left < b.right &&
        a.right > b.left &&
        a.top < b.bottom &&
        a.bottom > b.top;
  }

  static double computeIoU(Rect a, Rect b) {
    final interLeft = math.max(a.left, b.left);
    final interTop = math.max(a.top, b.top);
    final interRight = math.min(a.right, b.right);
    final interBottom = math.min(a.bottom, b.bottom);

    final interW = math.max(0.0, interRight - interLeft);
    final interH = math.max(0.0, interBottom - interTop);
    final interArea = interW * interH;
    if (interArea <= 0.0) return 0.0;

    final areaA = math.max(0.0, a.width) * math.max(0.0, a.height);
    final areaB = math.max(0.0, b.width) * math.max(0.0, b.height);
    final unionArea = areaA + areaB - interArea;
    return unionArea <= 0.0 ? 0.0 : interArea / unionArea;
  }

  static Rect _lerpRect(Rect a, Rect b, double t) {
    return Rect.fromLTRB(
      a.left + (b.left - a.left) * t,
      a.top + (b.top - a.top) * t,
      a.right + (b.right - a.right) * t,
      a.bottom + (b.bottom - a.bottom) * t,
    );
  }
}
