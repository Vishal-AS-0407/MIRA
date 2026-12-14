// Play / pause row for a voice note: button, progress bar, time. One player per bubble, created on first play.
import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import '../call/call_line.dart' show callDuration;
import '../i18n/i18n.dart';
import '../theme/tokens.dart';

class VoicePlayer extends StatefulWidget {
  const VoicePlayer({super.key, required this.url, required this.durationMs});

  /// Absolute URL of the audio (null while the note is still uploading).
  final String? url;
  final int durationMs;

  @override
  State<VoicePlayer> createState() => _VoicePlayerState();
}

class _VoicePlayerState extends State<VoicePlayer> {
  AudioPlayer? _player;
  final _subs = <StreamSubscription<Object?>>[];
  bool _playing = false;
  bool _loading = false;
  bool _failed = false;
  Duration _pos = Duration.zero;
  Duration? _total;

  Future<void> _toggle() async {
    final url = widget.url;
    if (url == null || _loading) return;
    final p = _player ??= _create();
    if (_playing) {
      await p.pause();
    } else if (_pos > Duration.zero && _pos < (_total ?? Duration.zero)) {
      await p.resume();
    } else {
      // Download once and play the local file: Android's media player was unreliable with streamed http URLs.
      setState(() => _loading = true);
      try {
        await p.play(DeviceFileSource(await _localCopy(url)));
      } catch (_) {
        if (mounted) setState(() => _failed = true);
      } finally {
        if (mounted) setState(() => _loading = false);
      }
    }
  }

  static final _cache = <String, String>{};

  static Future<String> _localCopy(String url) async {
    final hit = _cache[url];
    if (hit != null && File(hit).existsSync()) return hit;
    final res = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 30));
    if (res.statusCode != 200) throw HttpException('voice note ${res.statusCode}');
    final ext = url.split('?').first.split('.').last;
    final path = '${Directory.systemTemp.path}/cc_play_${url.hashCode.toUnsigned(32)}.${ext.length <= 4 ? ext : 'm4a'}';
    await File(path).writeAsBytes(res.bodyBytes);
    return _cache[url] = path;
  }

  AudioPlayer _create() {
    final p = AudioPlayer();
    _subs
      ..add(p.onPlayerStateChanged.listen((s) => mounted ? setState(() => _playing = s == PlayerState.playing) : null))
      ..add(p.onPositionChanged.listen((d) => mounted ? setState(() => _pos = d) : null))
      ..add(p.onDurationChanged.listen((d) => mounted ? setState(() => _total = d) : null))
      ..add(p.onPlayerComplete.listen((_) => mounted ? setState(() => _pos = Duration.zero) : null));
    return p;
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _player?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final total = _total ?? Duration(milliseconds: widget.durationMs);
    final progress = total.inMilliseconds == 0 ? 0.0 : (_pos.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0);
    final shown = _playing || _pos > Duration.zero ? _pos : total;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      IconButton(
        key: const ValueKey('voice-play'),
        tooltip: context.t(_playing ? 'chat.pause' : 'chat.play'),
        onPressed: widget.url == null ? null : _toggle,
        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
        style: IconButton.styleFrom(backgroundColor: AppColors.primary, foregroundColor: AppColors.white, disabledBackgroundColor: AppColors.line),
        icon: _loading
            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.white))
            : Icon(_failed ? Icons.error_outline_rounded : (_playing ? Icons.pause_rounded : Icons.play_arrow_rounded)),
      ),
      const SizedBox(width: 8),
      SizedBox(
        width: 120,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(value: progress, minHeight: 4, backgroundColor: AppColors.line, color: AppColors.primary),
        ),
      ),
      const SizedBox(width: 8),
      Text(callDuration(shown.inMilliseconds / 1000), style: AppFonts.body(size: 12.5, color: AppColors.meta)),
    ]);
  }
}
