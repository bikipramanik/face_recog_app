import 'dart:convert';

class RegisteredFace {
  final int? id;
  final String name;
  final List<double> embedding;
  final List<List<double>> embeddings;
  final String photoPath;
  final DateTime createdAt;

  RegisteredFace({
    this.id,
    required this.name,
    required this.embedding,
    List<List<double>>? embeddings,
    required this.photoPath,
    required this.createdAt,
  }) : embeddings = embeddings ?? [embedding];

  Map<String, dynamic> toMap() {
    return {
      if (id != null) 'id': id,
      'name': name,
      'embedding': jsonEncode(embedding),
      'embeddings': jsonEncode(embeddings),
      'photo_path': photoPath,
      'created_at': createdAt.toIso8601String(),
    };
  }

  factory RegisteredFace.fromMap(Map<String, dynamic> map) {
    final decoded = jsonDecode(map['embedding'] as String) as List<dynamic>;
    final primary = decoded.map((e) => (e as num).toDouble()).toList();

    List<List<double>> allEmbeddings = [primary];
    final rawMulti = map['embeddings'] as String?;
    if (rawMulti != null && rawMulti.isNotEmpty) {
      final decodedMulti = jsonDecode(rawMulti) as List<dynamic>;
      if (decodedMulti.isNotEmpty) {
        allEmbeddings = decodedMulti
            .map(
              (vec) => (vec as List<dynamic>)
                  .map((e) => (e as num).toDouble())
                  .toList(),
            )
            .toList();
      }
    }

    return RegisteredFace(
      id: map['id'] as int?,
      name: map['name'] as String,
      embedding: primary,
      embeddings: allEmbeddings,
      photoPath: map['photo_path'] as String,
      createdAt: DateTime.parse(map['created_at'] as String),
    );
  }
}
