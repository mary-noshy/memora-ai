import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'models.dart';
import 'wav.dart';

String newId() {
  final r = Random.secure(), b = List.generate(16, (_) => r.nextInt(256));
  b[6] = b[6] & 0x0f | 0x40;
  b[8] = b[8] & 0x3f | 0x80;
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
}

/// A recording on this phone that has not fully reached the server yet.
class Draft {
  Draft(this.dir, this.meta);
  final Directory dir;
  final Json meta;
  String get id => meta['id'];
  File get _file => File('${dir.path}/meta.json');

  void save() {
    final tmp = File('${dir.path}/meta.tmp')..writeAsStringSync(jsonEncode(meta), flush: true);
    tmp.renameSync(_file.path); // never leaves a half-written file
  }

  static Draft? open(Directory dir) {
    try {
      return Draft(dir, jsonDecode(File('${dir.path}/meta.json').readAsStringSync()) as Json);
    } on Object {
      return null;
    }
  }

  /// After a crash: repair the audio files and treat the recording as finished.
  void rescue() {
    final files = dir.listSync().whereType<File>().where((f) => f.path.endsWith('.wav')).toList();
    int n(File f) => int.parse(f.uri.pathSegments.last.split('.').first);
    files.sort((a, b) => n(a).compareTo(n(b)));
    var total = 0;
    final parts = <Json>[];
    for (final f in files) {
      final bytes = sealWav(f);
      if (bytes == 0) continue;
      parts.add({'name': f.uri.pathSegments.last, 'offset': total / bytesPerSecond});
      total += bytes;
    }
    meta
      ..['parts'] = parts
      ..['duration'] = total ~/ bytesPerSecond
      ..['finished'] = true;
    save();
  }
}

/// Keeps recordings safe on the phone until the server has all of them. Every step can be repeated.
class Outbox extends ChangeNotifier {
  Outbox(this.root);
  final Directory root;
  String? activeId; // being recorded right now
  bool _busy = false;
  String? lastProblem;

  SupabaseClient get _db => Supabase.instance.client;

  List<Draft> drafts(String? userId) => !root.existsSync()
      ? []
      : root.listSync().whereType<Directory>().map(Draft.open).nonNulls
          .where((d) => d.id != activeId && d.meta['user_id'] == userId).toList();

  Draft create({required String userId, required String workspaceId, required String source, required String spoken, required bool keepAudio, String? title}) {
    final id = newId();
    final now = DateTime.now().toUtc().toIso8601String();
    return Draft(Directory('${root.path}/$id')..createSync(recursive: true), {
      'id': id, 'user_id': userId, 'workspace_id': workspaceId, 'source': source, 'spoken': spoken, 'title': ?title,
      'keep_audio': keepAudio, 'started_at': now, 'informed_at': now, 'finished': false, 'duration': 0, 'parts': <Json>[],
    })..save();
  }

  void discard(Draft d) {
    d.dir.deleteSync(recursive: true);
    notifyListeners();
  }

  Future<void> sync() async {
    final user = _db.auth.currentUser?.id;
    if (_busy || user == null) return;
    _busy = true;
    lastProblem = null;
    try {
      for (final d in drafts(user)) {
        if (d.meta['finished'] != true) d.rescue();
        if ((d.meta['parts'] as List).isEmpty) {
          discard(d);
          continue;
        }
        await _send(d, user);
        d.dir.deleteSync(recursive: true);
        notifyListeners();
      }
    } on Object catch (e) {
      lastProblem = e.runtimeType.toString(); // kept on the phone, tried again later
      debugPrint('upload waiting: $lastProblem');
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> _send(Draft d, String user) async {
    final m = d.meta;
    await _once(() => _db.from('sessions').insert({
          'id': d.id, 'workspace_id': m['workspace_id'], 'source': m['source'], 'spoken': m['spoken'],
          'started_at': m['started_at'], 'participants_informed_at': m['informed_at'], 'keep_audio': m['keep_audio'],
          'duration_seconds': m['duration'], 'title': ?m['title'],
        }));
    for (final (i, p) in (m['parts'] as List).cast<Json>().indexed) {
      final path = '$user/${d.id}/${p['name']}';
      await _once(() => _db.storage.from('audio').upload(path, File('${d.dir.path}/${p['name']}')));
      await _once(() => _db.from('audio_parts').insert(
          {'session_id': d.id, 'workspace_id': m['workspace_id'], 'idx': i, 'path': path, 'offset_seconds': p['offset']}));
    }
    await _db.from('sessions').update({'status': 'queued'}).eq('id', d.id).eq('status', 'uploading');
    // The server's scheduler picks it up anyway if this nudge is lost.
    unawaited(_db.functions.invoke('process', body: {'session_id': d.id}).then((_) {}, onError: (_) {}));
  }

  /// "Already exists" means an earlier attempt got this far.
  Future<void> _once(Future<Object?> Function() step) async {
    try {
      await step();
    } on PostgrestException catch (e) {
      if (e.code != '23505') rethrow;
    } on StorageException catch (e) {
      if (e.statusCode != '409' && e.error != 'Duplicate') rethrow;
    }
  }
}
