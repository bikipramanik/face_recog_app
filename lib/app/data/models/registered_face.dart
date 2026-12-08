import 'dart:convert';

class RegisteredFace {
  final int? id;
  final String name;
  final List<double> embedding;
  final String photoPath;
  final DateTime createdAt;

  const RegisteredFace({
    this.id,
    required this.name,
    required this.embedding,
    required this.photoPath,
    required this.createdAt,
  });

  Map<String, dynamic> toMap() {
    return {
      if (id != null) 'id': id,
      'name': name,
      'embedding': jsonEncode(embedding),
      'photo_path': photoPath,
      'created_at': createdAt.toIso8601String(),
    };
  }

  factory RegisteredFace.fromMap(Map<String, dynamic> map) {
    final decoded = jsonDecode(map['embedding'] as String) as List<dynamic>;
    return RegisteredFace(
      id: map['id'] as int?,
      name: map['name'] as String,
      embedding: decoded.map((e) => (e as num).toDouble()).toList(),
      photoPath: map['photo_path'] as String,
      createdAt: DateTime.parse(map['created_at'] as String),
    );
  }
}
