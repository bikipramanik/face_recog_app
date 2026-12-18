import 'dart:io';

import 'package:face_recog_app/app/data/models/registered_face.dart';
import 'package:get/get.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

class LocalFaceStorageService extends GetxService {
  static const _dbName = 'face_recog.db';
  static const _tableName = 'registered_faces';

  Database? _db;

  Future<Database> get database async {
    if (_db != null) return _db!;
    _db = await _initDb();
    return _db!;
  }

  Future<Database> _initDb() async {
    final dbDir = await getDatabasesPath();
    final dbPath = '$dbDir/$_dbName';
    return openDatabase(
      dbPath,
      version: 3,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE $_tableName (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            person_id TEXT NOT NULL UNIQUE,
            name TEXT NOT NULL,
            embedding TEXT NOT NULL,
            embeddings TEXT,
            photo_path TEXT NOT NULL,
            created_at TEXT NOT NULL
          )
        ''');
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute('ALTER TABLE $_tableName ADD COLUMN embeddings TEXT');
        }
        if (oldVersion < 3) {
          await db.execute('ALTER TABLE $_tableName ADD COLUMN person_id TEXT');
          await db.execute(
            "UPDATE $_tableName SET person_id = 'legacy-' || id WHERE person_id IS NULL OR person_id = ''",
          );
          await db.execute(
            'CREATE UNIQUE INDEX IF NOT EXISTS idx_registered_faces_person_id ON $_tableName (person_id)',
          );
        }
      },
    );
  }

  /// Looks up a registered face by its unique [personId].
  Future<RegisteredFace?> findByPersonId(String personId) async {
    final db = await database;
    final rows = await db.query(
      _tableName,
      where: 'person_id = ?',
      whereArgs: [personId.trim()],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return RegisteredFace.fromMap(rows.first);
  }

  /// Persists the face image to app documents and saves the embedding(s) in SQLite.
  Future<RegisteredFace> saveFace({
    required String personId,
    required String name,
    required List<double> embedding,
    List<List<double>>? embeddings,
    required String sourceImagePath,
  }) async {
    final db = await database;
    final savedPath = await _copyPhotoToStorage(sourceImagePath);

    final record = RegisteredFace(
      personId: personId.trim(),
      name: name.trim(),
      embedding: embedding,
      embeddings: embeddings ?? [embedding],
      photoPath: savedPath,
      createdAt: DateTime.now(),
    );

    final id = await db.insert(_tableName, record.toMap());
    return RegisteredFace(
      id: id,
      personId: record.personId,
      name: record.name,
      embedding: record.embedding,
      embeddings: record.embeddings,
      photoPath: record.photoPath,
      createdAt: record.createdAt,
    );
  }

  /// Updates an existing registered person's name, embeddings, and photo in place.
  Future<RegisteredFace> updateFace({
    required int id,
    required String personId,
    required String name,
    required List<double> embedding,
    List<List<double>>? embeddings,
    required String sourceImagePath,
  }) async {
    final db = await database;
    final existing = await db.query(
      _tableName,
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    final oldPhotoPath =
        existing.isNotEmpty ? existing.first['photo_path'] as String? : null;

    final savedPath = await _copyPhotoToStorage(sourceImagePath);
    final record = RegisteredFace(
      id: id,
      personId: personId.trim(),
      name: name.trim(),
      embedding: embedding,
      embeddings: embeddings ?? [embedding],
      photoPath: savedPath,
      createdAt: DateTime.now(),
    );

    await db.update(
      _tableName,
      record.toMap(),
      where: 'id = ?',
      whereArgs: [id],
    );

    if (oldPhotoPath != null && oldPhotoPath != savedPath) {
      final oldFile = File(oldPhotoPath);
      if (await oldFile.exists()) {
        await oldFile.delete();
      }
    }

    return record;
  }

  Future<String> _copyPhotoToStorage(String sourceImagePath) async {
    final appDir = await getApplicationDocumentsDirectory();
    final facesDir = Directory('${appDir.path}/registered_faces');
    if (!await facesDir.exists()) {
      await facesDir.create(recursive: true);
    }
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final savedPath = '${facesDir.path}/face_$timestamp.jpg';
    await File(sourceImagePath).copy(savedPath);
    return savedPath;
  }

  Future<List<RegisteredFace>> getAllFaces() async {
    final db = await database;
    final rows = await db.query(
      _tableName,
      orderBy: 'created_at DESC',
    );
    return rows.map(RegisteredFace.fromMap).toList();
  }

  Future<void> deleteFace(int id) async {
    final db = await database;
    final rows = await db.query(
      _tableName,
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isNotEmpty) {
      final photoPath = rows.first['photo_path'] as String?;
      if (photoPath != null) {
        final file = File(photoPath);
        if (await file.exists()) {
          await file.delete();
        }
      }
    }
    await db.delete(_tableName, where: 'id = ?', whereArgs: [id]);
  }

  @override
  void onClose() {
    _db?.close();
    super.onClose();
  }
}
