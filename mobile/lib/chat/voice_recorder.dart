// Records a voice note as AAC in .m4a (audio/mp4), which the server's /api/voice/stt accepts and Sarvam transcribes.
import 'dart:io';

import 'package:record/record.dart';

class VoiceClip {
  const VoiceClip({required this.path, required this.durationMs});
  final String path;
  final int durationMs;

  static const contentType = 'audio/mp4';
}

class VoiceRecorder {
  final AudioRecorder _rec = AudioRecorder();
  DateTime? _startedAt;

  bool get isRecording => _startedAt != null;

  /// Starts recording; false when the microphone permission is refused.
  Future<bool> start() async {
    if (!await _rec.hasPermission()) return false;
    final path = '${Directory.systemTemp.path}/cc_voice_${DateTime.now().millisecondsSinceEpoch}.m4a';
    await _rec.start(const RecordConfig(encoder: AudioEncoder.aacLc, sampleRate: 16000, numChannels: 1, bitRate: 48000), path: path);
    _startedAt = DateTime.now();
    return true;
  }

  /// Stops and returns the clip (null if nothing usable was recorded, e.g. under half a second).
  Future<VoiceClip?> stop() async {
    final started = _startedAt;
    _startedAt = null;
    final path = await _rec.stop();
    if (path == null || started == null) return null;
    final ms = DateTime.now().difference(started).inMilliseconds;
    if (ms < 500) {
      await File(path).delete().catchError((_) => File(path));
      return null;
    }
    return VoiceClip(path: path, durationMs: ms);
  }

  Future<void> cancel() async {
    _startedAt = null;
    final path = await _rec.stop();
    if (path != null) await File(path).delete().catchError((_) => File(path));
  }

  Future<void> dispose() => _rec.dispose();
}
