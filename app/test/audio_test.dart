import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:memora/data/outbox.dart';
import 'package:memora/data/wav.dart';

Uint8List tone(int samples, int value) => Int16List.fromList(List.filled(samples, value)).buffer.asUint8List();

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('memora'));
  tearDown(() => tmp.deleteSync(recursive: true));
  int dataSize(File f) => ByteData.sublistView(f.readAsBytesSync()).getUint32(40, Endian.little);

  test('splits at a quiet moment, else at the hard limit, and loses nothing', () {
    final w = PartWriter(tmp, softLimit: 1000, hardLimit: 2000);
    w.add(tone(500, 9000)); // 1000 bytes, soft limit reached
    expect(w.add(tone(100, 9000)), isFalse, reason: 'still talking');
    expect(w.add(tone(100, 0)), isTrue, reason: 'quiet: new file');
    w.add(tone(1000, 9000));
    expect(w.add(tone(100, 9000)), isTrue, reason: 'hard limit');
    w.close();
    final files = [for (final p in w.parts) File('${tmp.path}/${p.name}')];
    expect(files.map(dataSize), [1200, 2200, 200]);
    expect(files.map((f) => f.lengthSync() - wavHeaderSize), [1200, 2200, 200]);
    expect(w.parts.map((p) => p.offset), [0, 1200 / bytesPerSecond, 3400 / bytesPerSecond]);
  });

  test('a recording cut off by a crash is repaired and ready to upload', () {
    final d = Outbox(tmp).create(userId: 'u', workspaceId: 'w', source: 'recording', spoken: 'mixed', keepAudio: false);
    PartWriter(d.dir, softLimit: 64000, hardLimit: 64000)
      ..add(tone(32000, 5000))
      ..add(tone(16000, 5000))
      ..close();
    // What a crash leaves behind: the last file's header still says it is empty.
    (File('${d.dir.path}/1.wav').openSync(mode: FileMode.append)..setPositionSync(0)..writeFromSync(wavHeader(0))).closeSync();
    final back = Outbox(tmp).drafts('u').single..rescue();
    expect(back.meta['duration'], 3);
    expect((back.meta['parts'] as List).map((p) => p['offset']), [0, 2]);
    expect(dataSize(File('${d.dir.path}/1.wav')), 32000);
  });

  test('drafts of another account on the same phone are left alone', () {
    Outbox(tmp).create(userId: 'someone', workspaceId: 'w', source: 'upload', spoken: 'auto', keepAudio: false);
    expect(Outbox(tmp).drafts('u'), isEmpty);
  });

  test('ids are valid UUIDs', () {
    expect(newId(), matches(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')));
  });
}
