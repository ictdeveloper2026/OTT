import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:media_kit/media_kit.dart' hide PlayerState;
import 'package:media_kit_video/media_kit_video.dart';
import 'package:youtube_player_flutter/youtube_player_flutter.dart' hide PlayerState;
import 'package:youtube_player_flutter/youtube_player_flutter.dart' as ytp show PlayerState;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../../core/theme/app_theme.dart';
import '../../blocs/player/player_bloc.dart';
import '../../widgets/player/player_controls.dart';
import '../../widgets/episode_drawer.dart';
import '../../widgets/player/subtitle_selector.dart';
import '../../widgets/player/quality_selector.dart';
import '../../widgets/player/audio_selector.dart';

class VideoPlayerScreen extends StatefulWidget {
  final String contentId;
  final int startPosition;
  const VideoPlayerScreen({super.key, required this.contentId, this.startPosition = 0});

  @override
  State<VideoPlayerScreen> createState() => _VideoPlayerScreenState();
}

class _VideoPlayerScreenState extends State<VideoPlayerScreen> {
  Player? _player;
  VideoController? _controller;
  YoutubePlayerController? _ytController;
  InAppWebViewController? _vimeoController;

  bool _showControls = true;
  bool _isFullscreen = false;
  Timer? _hideTimer;
  Timer? _progressTimer;
  String _playerType = 'HLS'; // HLS | YouTube | Vimeo

  // Granular playback-telemetry tracking (shared across HLS / YouTube / Vimeo paths).
  int _lastObservedPosition = 0;
  bool _playStarted = false;
  static const int _seekThresholdSeconds = 4;
  // YouTube listener needs to debounce on state transitions; Vimeo reports duration via JS.
  bool? _lastYtPlaying;
  bool _ytEnded = false;
  int _mediaDurationSeconds = 0;

  // QoE (quality-of-experience) tracking: startup time, rebuffer stalls, errors.
  DateTime? _openedAt;          // when the stream was opened — start of the startup clock
  bool _startupRecorded = false;
  DateTime? _rebufferStartedAt; // non-null while a mid-playback stall is in progress
  bool _ytErrorRecorded = false;
  static const int _minRebufferMs = 250; // ignore sub-250ms blips

  // Stream URL the media_kit player was last opened with. Guards the BlocConsumer
  // listener so it only (re)builds the player when the stream actually changes —
  // not on every PlayerReady copyWith (play/pause/seek/subtitle/quality/etc.).
  String? _currentStreamUrl;
  // Persist track selections so they survive a quality re-open.
  Map<String, dynamic>? _selectedSubtitle;
  String _selectedQuality = 'Auto';

  @override
  void initState() {
    super.initState();
    WakelockPlus.enable();
    _enterFullscreen();
    context.read<PlayerBloc>().add(PlayerInitialized(contentId: widget.contentId));
  }

  void _enterFullscreen() {
    SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  void _exitFullscreen() {
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp, DeviceOrientation.portraitDown]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  void _initHLSPlayer(String url) {
    _player = Player();
    _controller = VideoController(_player!);
    _openedAt = DateTime.now();
    _player!.open(Media(url, start: Duration(seconds: widget.startPosition)));
    _lastObservedPosition = widget.startPosition;
    // Position ticks (~1/s) drive local seek detection only; the periodic timer owns network
    // progress sync so we don't hammer the API every second.
    _player!.stream.position.listen((pos) {
      _detectSeek(pos.inSeconds);
      _lastObservedPosition = pos.inSeconds;
    });
    _player!.stream.playing.listen(_onPlayingChanged);
    _player!.stream.buffering.listen(_trackBuffering);
    _player!.stream.error.listen((_) => _recordQoe('playback_error', 0, _lastObservedPosition));
    _player!.stream.completed.listen((done) { if (done) _recordPlayback('complete', _lastObservedPosition); });
    _startProgressSync();
  }

  // Emit play on first start, resume on subsequent starts, pause on stop — first-party telemetry.
  void _onPlayingChanged(bool playing) {
    if (playing) {
      _recordStartupIfFirst(_lastObservedPosition);
      _recordPlayback(_playStarted ? 'resume' : 'play', _lastObservedPosition);
      _playStarted = true;
    } else if (_playStarted) {
      _recordPlayback('pause', _lastObservedPosition);
    }
  }

  // A position jump larger than a normal tick is a user seek; record it with from/to positions.
  void _detectSeek(int newSeconds) {
    if (_playStarted && (newSeconds - _lastObservedPosition).abs() > _seekThresholdSeconds) {
      _recordPlayback('seek', _lastObservedPosition, seekTo: newSeconds);
    }
  }

  void _recordPlayback(String type, int position, {int? seekTo}) {
    if (!mounted) return;
    if (context.read<PlayerBloc>().state is PlayerReady) {
      context.read<PlayerBloc>().add(PlayerPlaybackEventOccurred(type: type, position: position, seekTo: seekTo));
    }
  }

  void _recordQoe(String type, int valueMs, int position) {
    if (!mounted) return;
    if (context.read<PlayerBloc>().state is PlayerReady) {
      context.read<PlayerBloc>().add(PlayerQoeEventOccurred(type: type, valueMs: valueMs, position: position));
    }
  }

  // Records time-to-first-frame once, on the first transition into playback.
  void _recordStartupIfFirst(int position) {
    if (_startupRecorded || _openedAt == null) return;
    _recordQoe('startup', DateTime.now().difference(_openedAt!).inMilliseconds, position);
    _startupRecorded = true;
  }

  // Brackets a mid-playback stall: [buffering]=true opens it, false closes it and reports the gap.
  // Initial buffering (before startup) is the startup cost, not a rebuffer.
  void _trackBuffering(bool buffering) {
    if (!_startupRecorded) return;
    if (buffering) {
      _rebufferStartedAt ??= DateTime.now();
    } else if (_rebufferStartedAt != null) {
      final ms = DateTime.now().difference(_rebufferStartedAt!).inMilliseconds;
      _rebufferStartedAt = null;
      if (ms >= _minRebufferMs) _recordQoe('rebuffer', ms, _lastObservedPosition);
    }
  }

  void _disposePlayers() {
    _progressTimer?.cancel();
    _playStarted = false;
    _lastYtPlaying = null;
    _ytEnded = false;
    _mediaDurationSeconds = 0;
    _openedAt = null;
    _startupRecorded = false;
    _rebufferStartedAt = null;
    _ytErrorRecorded = false;
    _player?.dispose();
    _player = null;
    _controller = null;
    _ytController?.removeListener(_onYtChanged);
    _ytController?.dispose();
    _ytController = null;
    _vimeoController = null;
  }

  /// Apply a subtitle track (or turn captions off when [sub] is null).
  void _applySubtitle(Map<String, dynamic>? sub) {
    _selectedSubtitle = sub;
    final p = _player;
    if (p == null) return;
    if (sub == null || (sub['url'] as String?) == null) {
      p.setSubtitleTrack(SubtitleTrack.no());
    } else {
      p.setSubtitleTrack(SubtitleTrack.uri(
        sub['url'] as String,
        title: sub['label']?.toString(),
        language: sub['language']?.toString(),
      ));
    }
  }

  /// Switch the HLS rendition by re-opening at the current position, then
  /// re-apply the active subtitle (a fresh Media resets the subtitle track).
  Future<void> _applyQuality(String label, String url) async {
    final p = _player;
    if (p == null || url.isEmpty) return;
    _selectedQuality = label;
    final pos = p.state.position;
    await p.open(Media(url, start: pos));
    if (_selectedSubtitle != null) _applySubtitle(_selectedSubtitle);
  }

  void _initYouTubePlayer(String videoId) {
    _ytController = YoutubePlayerController(
      initialVideoId: videoId,
      flags: YoutubePlayerFlags(
        autoPlay: true,
        mute: false,
        startAt: widget.startPosition,
        enableCaption: true,
      ),
    );
    _lastObservedPosition = widget.startPosition;
    _openedAt = DateTime.now();
    _ytController!.addListener(_onYtChanged);
    _startProgressSync();
  }

  // Bridges youtube_player_flutter state/position into the same granular + QoE telemetry as HLS.
  void _onYtChanged() {
    final c = _ytController;
    if (c == null || !c.value.isReady) return;

    if (c.value.hasError && !_ytErrorRecorded) {
      _recordQoe('playback_error', 0, _lastObservedPosition);
      _ytErrorRecorded = true;
    }

    final pos = c.value.position.inSeconds;
    _detectSeek(pos);
    _lastObservedPosition = pos;

    switch (c.value.playerState) {
      case ytp.PlayerState.playing:
        _trackBuffering(false); // leaving any buffering state closes an open stall
        _recordStartupIfFirst(pos);
        if (_lastYtPlaying != true) {
          _recordPlayback(_playStarted ? 'resume' : 'play', pos);
          _playStarted = true;
          _lastYtPlaying = true;
        }
        break;
      case ytp.PlayerState.buffering:
        _trackBuffering(true);
        break;
      case ytp.PlayerState.paused:
        if (_lastYtPlaying == true && _playStarted) {
          _recordPlayback('pause', pos);
          _lastYtPlaying = false;
        }
        break;
      case ytp.PlayerState.ended:
        if (!_ytEnded) {
          _recordPlayback('complete', pos);
          _ytEnded = true;
        }
        break;
      default:
        break;
    }
  }

  // Current playhead, resolved from whichever player backs the active stream.
  int _currentPositionSeconds() {
    switch (_playerType) {
      case 'YouTube': return _ytController?.value.position.inSeconds ?? _lastObservedPosition;
      case 'Vimeo': return _lastObservedPosition; // updated from the Vimeo JS bridge
      default: return _player?.state.position.inSeconds ?? _lastObservedPosition;
    }
  }

  int _currentDurationSeconds() {
    switch (_playerType) {
      case 'YouTube': return _ytController?.metadata.duration.inSeconds ?? _mediaDurationSeconds;
      case 'Vimeo': return _mediaDurationSeconds;
      default: return _player?.state.duration.inSeconds ?? _mediaDurationSeconds;
    }
  }

  void _syncProgress(int seconds) {
    final state = context.read<PlayerBloc>().state;
    if (state is PlayerReady) {
      final dur = _currentDurationSeconds();
      context.read<PlayerBloc>().add(PlayerProgressSynced(
        contentId: state.content.id, position: seconds, duration: dur > 0 ? dur : state.duration));
    }
  }

  void _startProgressSync() {
    _progressTimer?.cancel(); // never stack timers across player rebuilds
    _progressTimer = Timer.periodic(const Duration(seconds: 15), (_) => _syncProgress(_currentPositionSeconds()));
  }

  void _resetHideTimer() {
    _hideTimer?.cancel();
    setState(() => _showControls = true);
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _showControls = false);
    });
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _progressTimer?.cancel();
    _player?.dispose();
    _ytController?.dispose();
    WakelockPlus.disable();
    _exitFullscreen();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<OttColors>()!;

    return BlocConsumer<PlayerBloc, PlayerState>(
      listener: (context, state) {
        if (state is PlayerReady) {
          // Only (re)build the player when the underlying stream changes (first
          // load or an episode switch). Subtitle/quality/play-state changes
          // re-emit PlayerReady but must not restart playback.
          if (state.streamInfo.url == _currentStreamUrl) return;
          _currentStreamUrl = state.streamInfo.url;
          _disposePlayers();
          _selectedSubtitle = null;
          _selectedQuality = 'Auto';
          if (state.streamInfo.isYoutube) {
            _playerType = 'YouTube';
            _initYouTubePlayer(state.streamInfo.youtubeVideoId ?? '');
          } else if (state.streamInfo.isVimeo) {
            _playerType = 'Vimeo';
          } else {
            _playerType = 'HLS';
            _initHLSPlayer(state.streamInfo.url);
          }
        }
      },
      builder: (context, state) {
        return Scaffold(
          backgroundColor: Colors.black,
          body: GestureDetector(
            onTap: _resetHideTimer,
            child: Stack(
              children: [
                _buildVideoView(state),
                if (state is PlayerReady) ...[
                  AnimatedOpacity(
                    opacity: _showControls ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 300),
                    child: PlayerControls(
                      content: state.content,
                      player: _player,
                      ytController: _ytController,
                      playerType: _playerType,
                      isFullscreen: _isFullscreen,
                      onBack: () { context.pop(); },
                      onFullscreen: () {
                        setState(() => _isFullscreen = !_isFullscreen);
                        _isFullscreen ? _enterFullscreen() : _exitFullscreen();
                      },
                      onQualityTap: () => _showQualitySelector(context, state),
                      onSubtitleTap: () => _showSubtitleSelector(context, state),
                      onAudioTap: () => _showAudioSelector(context, state),
                      onEpisodeTap: state.content.seriesInfo != null ? () => _showEpisodeDrawer(context) : null,
                    ),
                  ),
                ],
                if (state is PlayerLoading)
                  const Center(child: CircularProgressIndicator(color: Colors.white)),
                if (state is PlayerError)
                  Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.error_outline, color: Colors.white54, size: 64),
                    const SizedBox(height: 12),
                    Text(state.message, style: const TextStyle(color: Colors.white70)),
                    const SizedBox(height: 16),
                    ElevatedButton(onPressed: () => context.pop(), child: const Text('Go Back')),
                  ])),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildVideoView(PlayerState state) {
    if (state is! PlayerReady) return const SizedBox.expand(child: ColoredBox(color: Colors.black));

    switch (_playerType) {
      case 'YouTube':
        if (_ytController == null) return const SizedBox.expand(child: ColoredBox(color: Colors.black));
        return YoutubePlayer(
          controller: _ytController!,
          showVideoProgressIndicator: false,
          width: double.infinity,
        );

      case 'Vimeo':
        // Load a local wrapper that hosts the Vimeo iframe + Player.js so we can bridge
        // play/pause/seek/ended/timeupdate back to Flutter for first-party telemetry.
        return InAppWebView(
          initialData: InAppWebViewInitialData(
            data: _vimeoHtml(state.streamInfo.vimeoVideoId ?? '', widget.startPosition),
            baseUrl: WebUri('https://player.vimeo.com'),
          ),
          initialSettings: InAppWebViewSettings(
            allowsInlineMediaPlayback: true,
            mediaPlaybackRequiresUserGesture: false,
            allowsAirPlayForMediaPlayback: true,
            transparentBackground: true,
          ),
          onWebViewCreated: (c) {
            _vimeoController = c;
            c.addJavaScriptHandler(handlerName: 'vimeoEvent', callback: (args) => _onVimeoEvent(args));
            _lastObservedPosition = widget.startPosition;
            _startProgressSync();
          },
        );

      default: // HLS
        if (_controller == null) return const SizedBox.expand(child: ColoredBox(color: Colors.black));
        return Video(controller: _controller!, controls: NoVideoControls, fit: BoxFit.contain, filterQuality: FilterQuality.high);
    }
  }

  // Receives {type, position, to?, duration?} from the Vimeo Player.js bridge. Throttled
  // 'progress' pings only update local state (the 15s timer owns network sync); the rest map
  // straight onto the shared granular telemetry.
  void _onVimeoEvent(List<dynamic> args) {
    if (args.isEmpty || args.first is! Map) return;
    final m = Map<String, dynamic>.from(args.first as Map);
    final type = (m['type'] ?? '').toString();
    final pos = ((m['position'] ?? 0) as num).toInt();
    final dur = m['duration'] == null ? 0 : ((m['duration']) as num).toInt();
    if (dur > 0) _mediaDurationSeconds = dur;

    if (type == 'progress') {
      _lastObservedPosition = pos;
      return;
    }
    if (type == 'startup' || type == 'rebuffer' || type == 'playback_error') {
      final ms = m['ms'] == null ? 0 : ((m['ms']) as num).toInt();
      _recordQoe(type, ms, pos);
      return;
    }
    final to = m['to'] == null ? null : ((m['to']) as num).toInt();
    if (type == 'play' || type == 'resume') _playStarted = true;
    _lastObservedPosition = (type == 'seek' && to != null) ? to : pos;
    _recordPlayback(type, pos, seekTo: to);
  }

  // Self-contained page: Vimeo iframe + Player.js, forwarding events over the JS handler bridge.
  String _vimeoHtml(String videoId, int startAt) => '''
<!DOCTYPE html>
<html>
<head>
<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
<style>html,body{margin:0;height:100%;background:#000;overflow:hidden}iframe{width:100%;height:100%;border:0}</style>
</head>
<body>
<iframe id="vp" src="https://player.vimeo.com/video/$videoId?autoplay=1&byline=0&portrait=0&title=0#t=${startAt}s"
  allow="autoplay; fullscreen; picture-in-picture" allowfullscreen></iframe>
<script src="https://player.vimeo.com/api/player.js"></script>
<script>
  (function(){
    var player = new Vimeo.Player(document.getElementById('vp'));
    var started = false, lastPos = $startAt, lastSent = -1;
    var t0 = Date.now(), startupSent = false, bufAt = 0; // QoE clocks
    function post(obj){ if (window.flutter_inappwebview) { window.flutter_inappwebview.callHandler('vimeoEvent', obj); } }
    player.on('play', function(d){
      if (!startupSent) { post({type:'startup', ms: Date.now() - t0, position: Math.floor(d.seconds||0)}); startupSent = true; }
      post({type: started ? 'resume' : 'play', position: Math.floor(d.seconds||0), duration: Math.floor(d.duration||0)}); started = true;
    });
    player.on('pause', function(d){ if (started) post({type:'pause', position: Math.floor(d.seconds||0), duration: Math.floor(d.duration||0)}); });
    player.on('ended', function(d){ post({type:'complete', position: Math.floor(d.seconds||0), duration: Math.floor(d.duration||0)}); });
    player.on('seeked', function(d){ post({type:'seek', position: Math.floor(lastPos), to: Math.floor(d.seconds||0), duration: Math.floor(d.duration||0)}); lastPos = d.seconds||0; });
    player.on('bufferstart', function(){ bufAt = Date.now(); });
    player.on('bufferend', function(){ if (bufAt && startupSent) { post({type:'rebuffer', ms: Date.now() - bufAt, position: Math.floor(lastPos)}); } bufAt = 0; });
    player.on('error', function(){ post({type:'playback_error', ms: 0, position: Math.floor(lastPos)}); });
    player.on('timeupdate', function(d){
      lastPos = d.seconds || 0;
      var sec = Math.floor(lastPos);
      if (sec !== lastSent) { lastSent = sec; post({type:'progress', position: sec, duration: Math.floor(d.duration||0)}); }
    });
  })();
</script>
</body>
</html>
''';

  void _showQualitySelector(BuildContext context, PlayerReady state) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => QualitySelector(
        qualities: state.streamInfo.qualities,
        masterUrl: state.streamInfo.url,
        selectedQuality: _selectedQuality,
        onSelect: (label, url) {
          _applyQuality(label, url);
          context.read<PlayerBloc>().add(PlayerQualityChanged(quality: label));
          Navigator.pop(context);
        },
      ),
    );
  }

  void _showSubtitleSelector(BuildContext context, PlayerReady state) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => SubtitleSelector(
        subtitles: state.streamInfo.subtitles,
        selectedUrl: _selectedSubtitle?['url'] as String?,
        onSelect: (sub) {
          _applySubtitle(sub);
          context.read<PlayerBloc>().add(PlayerSubtitleChanged(subtitle: sub?['url'] as String?));
          Navigator.pop(context);
        },
      ),
    );
  }

  void _showAudioSelector(BuildContext context, PlayerReady state) {
    final p = _player;
    if (p == null) return;
    // media_kit detects the manifest's audio renditions at runtime; the backend
    // audioTracks (if any) only enrich the labels by language code.
    final tracks = p.state.tracks.audio.where((t) => t.id != 'no').toList();
    final backendTracks = state.streamInfo.audioTracks;

    String labelFor(AudioTrack t) {
      if (t.id == 'auto') return 'Auto';
      final lang = t.language;
      if (lang != null && lang.isNotEmpty) {
        for (final b in backendTracks) {
          if ((b['language']?.toString().toLowerCase() ?? '') == lang.toLowerCase()) {
            return (b['label'] ?? b['language']).toString();
          }
        }
      }
      return t.title?.isNotEmpty == true ? t.title! : (lang ?? 'Track ${t.id}');
    }

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => AudioSelector(
        options: [for (final t in tracks) AudioOption(id: t.id, label: labelFor(t))],
        selectedId: p.state.track.audio.id,
        onSelect: (id) {
          final track = tracks.firstWhere((t) => t.id == id);
          p.setAudioTrack(track);
          Navigator.pop(context);
        },
      ),
    );
  }

  void _showEpisodeDrawer(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => EpisodeDrawer(
        seasons: (context.read<PlayerBloc>().state as PlayerReady).content.seasons,
        currentEpisodeId: null,
        onEpisodeSelected: (ep) {
          Navigator.pop(context);
          context.pushReplacement('/play/${ep.id}');
        },
      ),
    );
  }
}
