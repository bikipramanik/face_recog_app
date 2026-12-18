import 'dart:ui';

enum FaceRecognitionStatus {
  recognizing,
  recognized,
  notRegistered,
}

class TrackedFace {
  final int trackingId;
  final DateTime firstSeenAt;
  final int firstSeenEpochUs;
  int lastDetectedEpochUs;
  int? mlKitTrackingId;
  Rect boundingBox;
  double? headYaw;
  double? lastRecognizedYaw;
  FaceRecognitionStatus status;
  String? matchedPersonId;
  String? name;
  double? similarity;
  DateTime? lastRecognizedAt;
  DateTime lastSeenAt;
  int recognitionAttempts;
  bool isProcessing;
  bool needsReRecognition;

  TrackedFace({
    required this.trackingId,
    required this.firstSeenAt,
    required this.firstSeenEpochUs,
    required this.lastDetectedEpochUs,
    this.mlKitTrackingId,
    required this.boundingBox,
    this.headYaw,
    this.lastRecognizedYaw,
    this.status = FaceRecognitionStatus.recognizing,
    this.name,
    this.similarity,
    this.lastRecognizedAt,
    required this.lastSeenAt,
    this.recognitionAttempts = 0,
    this.isProcessing = false,
    this.needsReRecognition = true,
  });

  String get displayLabel {
    switch (status) {
      case FaceRecognitionStatus.recognizing:
        return 'Recognizing...';
      case FaceRecognitionStatus.recognized:
        return name ?? 'Recognizing...';
      case FaceRecognitionStatus.notRegistered:
        return 'Not Registered';
    }
  }
}

class FaceChipSummary {
  final int trackingId;
  final FaceRecognitionStatus status;
  final String label;

  const FaceChipSummary({
    required this.trackingId,
    required this.status,
    required this.label,
  });

  @override
  bool operator ==(Object other) {
    return other is FaceChipSummary &&
        other.trackingId == trackingId &&
        other.status == status &&
        other.label == label;
  }

  @override
  int get hashCode => Object.hash(trackingId, status, label);
}
