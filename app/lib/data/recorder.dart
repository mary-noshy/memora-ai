import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:record/record.dart';

import 'outbox.dart';
import 'wav.dart';

class Recorder extends ChangeNotifier {
  Recorder(this.outbox);
  final Outbox outbox;
  static const _service = MethodChannel('memora/recording');

  final _mic = AudioRecorder();
  Draft? _draft;
  PartWriter? _writer;
  StreamSubscription<Uint8List>? _sub;
  StreamSubscription<RecordState>? _states;
  bool paused = false, _stopping = false;
  double loudness = 0;

  bool get active => _draft != null;
  Duration get elapsed => _writer?.elapsed ?? Duration.zero;

  /// Returns false when microphone permission is refused.
  Future<bool> start({required String userId, required String workspaceId, required String spoken, required bool keepAudio, required String notice}) async {
    if (active) return true;
    if (!await _mic.hasPermission()) return false;
    final d = outbox.create(userId: userId, workspaceId: workspaceId, source: 'recording', spoken: spoken, keepAudio: keepAudio);
    outbox.activeId = d.id;
    _draft = d;
    _writer = PartWriter(d.dir);
    paused = false;
    try {
      // Android only keeps the microphone with the screen off while this visible notification is up.
      if (Platform.isAndroid) await _service.invokeMethod('start', notice);
      final stream = await _mic.startStream(const RecordConfig(
        encoder: AudioEncoder.pcm16bits, sampleRate: sampleRate, numChannels: 1,
        audioInterruption: AudioInterruptionMode.pauseResume, // a phone call pauses, then recording continues
      ));
      _states = _mic.onStateChanged().listen((s) {
        paused = s == RecordState.pause;
        notifyListeners();
      });
      _sub = stream.listen(_onAudio, onError: (Object _) => stop(), onDone: stop);
    } on Object {
      await _release();
      outbox.discard(d);
      rethrow;
    }
    notifyListeners();
    return true;
  }

  void _onAudio(Uint8List pcm) {
    final w = _writer;
    if (w == null || pcm.isEmpty) return;
    try {
      if (w.add(pcm)) _saveProgress();
    } on FileSystemException {
      unawaited(stop()); // storage full: keep what we have
      return;
    }
    loudness = level(pcm);
    notifyListeners();
  }

  void _saveProgress() {
    _draft!.meta
      ..['parts'] = [for (final p in _writer!.parts) <String, dynamic>{'name': p.name, 'offset': p.offset}]
      ..['duration'] = elapsed.inSeconds;
    _draft!.save();
  }

  Future<void> togglePause() => paused ? _mic.resume() : _mic.pause();

  Future<void> stop({bool discard = false}) async {
    final d = _draft;
    if (d == null || _stopping) return;
    _stopping = true;
    try {
      await _mic.stop();
      await Future<void>.delayed(const Duration(milliseconds: 200)); // let the last audio arrive
      if (!discard) {
        _writer!.close();
        _saveProgress();
        d.meta['finished'] = true;
        d.save();
      }
    } on Object catch (e) {
      debugPrint('stop: ${e.runtimeType}'); // the outbox repairs unfinished files
    } finally {
      _writer?.close();
      await _release();
      _stopping = false;
    }
    if (discard) outbox.discard(d);
    notifyListeners();
    unawaited(outbox.sync());
  }

  Future<void> _release() async {
    await _sub?.cancel();
    await _states?.cancel();
    if (Platform.isAndroid) {
      try {
        await _service.invokeMethod('stop');
      } on PlatformException catch (e) {
        debugPrint('service: ${e.code}');
      }
    }
    _sub = null;
    _states = null;
    _draft = null;
    _writer = null;
    loudness = 0;
    outbox.activeId = null;
  }
}
