import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

const sampleRate = 16000;
const bytesPerSecond = sampleRate * 2; // 16-bit mono
const wavHeaderSize = 44;

Uint8List wavHeader(int dataBytes) {
  final b = ByteData(wavHeaderSize);
  void tag(int at, String s) {
    for (var i = 0; i < 4; i++) {
      b.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  b.setUint32(4, 36 + dataBytes, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  b.setUint32(16, 16, Endian.little);
  b.setUint16(20, 1, Endian.little);
  b.setUint16(22, 1, Endian.little);
  b.setUint32(24, sampleRate, Endian.little);
  b.setUint32(28, bytesPerSecond, Endian.little);
  b.setUint16(32, 2, Endian.little);
  b.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  b.setUint32(40, dataBytes, Endian.little);
  return b.buffer.asUint8List();
}

/// Writes the true length into the header. Also rescues files left behind by a crash.
/// Returns the audio length in bytes.
int sealWav(File file) {
  final data = max(0, file.lengthSync() - wavHeaderSize) & ~1;
  final raf = file.openSync(mode: FileMode.append);
  try {
    raf.setPositionSync(0);
    raf.writeFromSync(wavHeader(data));
  } finally {
    raf.closeSync();
  }
  return data;
}

/// Loudness from 0 (silent) to 1.
double level(Uint8List pcm) {
  final n = pcm.length ~/ 2;
  if (n == 0) return 0;
  final b = ByteData.sublistView(pcm);
  var sum = 0.0;
  for (var i = 0; i < n; i++) {
    final s = b.getInt16(i * 2, Endian.little) / 32768;
    sum += s * s;
  }
  final db = 10 * log(sum / n + 1e-10) / ln10;
  return ((db + 60) / 60).clamp(0.0, 1.0);
}

/// Splits one continuous stream into files of about five minutes, cutting at quiet moments.
class PartWriter {
  PartWriter(this.dir, {this.softLimit = 270 * bytesPerSecond, this.hardLimit = 300 * bytesPerSecond});
  final Directory dir;
  final int softLimit, hardLimit;
  final parts = <({String name, double offset})>[];
  RandomAccessFile? _out;
  int _partBytes = 0, totalBytes = 0;

  Duration get elapsed => Duration(milliseconds: totalBytes * 1000 ~/ bytesPerSecond);

  /// Returns true when a new file was started, so the caller can save progress.
  bool add(Uint8List pcm) {
    var opened = false;
    final aligned = _partBytes.isEven;
    if (_out != null && aligned && (_partBytes >= hardLimit || (_partBytes >= softLimit && level(pcm) < 0.25))) close();
    if (_out == null) {
      final name = '${parts.length}.wav';
      _out = File('${dir.path}/$name').openSync(mode: FileMode.write)..writeFromSync(wavHeader(0));
      parts.add((name: name, offset: totalBytes / bytesPerSecond));
      _partBytes = 0;
      opened = true;
    }
    _out!.writeFromSync(pcm);
    _partBytes += pcm.length;
    totalBytes += pcm.length;
    return opened;
  }

  void close() {
    if (_out == null) return;
    _out!.closeSync();
    _out = null;
    sealWav(File('${dir.path}/${parts.last.name}'));
  }
}
