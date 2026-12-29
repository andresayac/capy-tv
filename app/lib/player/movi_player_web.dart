// The app's player in a browser, behind media_kit's Player so the player screen reads it like
// any other: a film or an episode (a file) plays in a <movi-player>, an HLS or DASH stream (the
// live channels) in the browser's own <video>, as before.
//
// Why movi for files, measured on the panel's films (2026-11-11): the <video> plays AC-3 and E-AC-3
// without sound, cannot open AVI, FLV or MPG, cannot switch the audio language, and fails on the
// newest 10-bit HEVC films. movi reads the file itself (FFmpeg in WebAssembly), decodes with the
// device's hardware through WebCodecs, lists and switches the languages, and with the fixes in
// web/movi/capy-movi.js plays those HEVC films too, falling back to software decoding when the
// hardware gives no picture.
//
// The picture is the container this player owns (see [CapyWebPlayer.viewType]), shown by
// [MoviPicture]; the <video> is still shown by media_kit's own Video widget.
//
// movi reads the file with fetch, so the file must be readable with CORS: the address given is
// the video proxy's (see app_url.dart). If movi cannot open it at all, the same file is given to
// the <video> instead, as the app did before.
//
// A live channel goes to movi too when the <video> gives it sound and no picture: MPEG-2, a channel
// captured off the air, which no browser decodes and hls.js leaves out. The player screen asks for
// it with [moviLiveMedia]: movi reads the channel's endless .ts and decodes the picture itself, in
// software. If movi cannot open it, the <video> plays the HLS again, sound only, as before.
//
// Picture in picture (see pip.dart) is the browser's own small window for the <video>, and movi's
// for its canvas (Document Picture-in-Picture, with movi's controls there).
import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:ui_web' as ui_web;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'pip.dart';

@JS('document.createElement')
external JSObject _createElement(JSString tag);

@JS('customElements.whenDefined')
external JSPromise<JSAny?> _whenDefined(JSString name);

/// A player for the app: files in movi, streams in the browser's <video>.
Player newPlayer({required bool hardware}) {
  const configuration = PlayerConfiguration(logLevel: MPVLogLevel.warn);
  return Player(
    configuration: configuration,
    platformPlayer: CapyWebPlayer(configuration: configuration, hardware: hardware),
  );
}

/// Whether [player] plays the file itself, picture and sound, with its languages: true while
/// movi has it. The hidden sound element of movi_sound.dart is then not wanted.
bool playsFilesItself(Player player) {
  final p = player.platform;
  return p is CapyWebPlayer && p.moviActive.value;
}

/// How long a file may take to show its first frame in movi before the player screen gives up:
/// it reads the file's head and probes it first, which through a proxy took up to half a minute.
const moviStartTimeout = Duration(seconds: 45);

/// The extra of a [Media] that movi should play as a live channel: the channel's HLS address,
/// which the <video> plays again if movi cannot.
const _liveExtra = 'capyMoviLive';

/// What plays the live channel at [ts] (its endless .ts, readable with CORS) in movi rather than
/// in the <video>, which plays [hls] instead if movi cannot open it.
Media moviLiveMedia({required String ts, required String hls, Map<String, String>? headers}) =>
    Media(ts, httpHeaders: headers, extras: {_liveExtra: hls});

/// Whether [player] plays a live channel in movi, as [moviLiveMedia] asked: false once it went
/// back to the <video>.
bool playsLiveInMovi(Player player) {
  final p = player.platform;
  return p is CapyWebPlayer && p.moviActive.value && p._liveHls != null;
}

/// Whether this browser has a small window of its own for a picture, over the other windows (see
/// [Pip]): the <video>'s in Chrome, Edge and Safari, and for what movi plays its Document
/// Picture-in-Picture window, in Chrome and Edge on a computer. Not Firefox, which has none to ask
/// for.
bool browserPipSupported() => _videoPipEnabled() || _moviPipEnabled();

/// Whether what [player] plays now can go to the small window: what movi plays only where its own
/// window opens.
bool browserPipFor(Player player) {
  final p = player.platform;
  if (p is! CapyWebPlayer) return false;
  return p.moviActive.value ? _moviPipEnabled() : _videoPipEnabled();
}

/// Opens [player]'s small window; false where the browser would not (see [CapyWebPlayer.enterPip]).
Future<bool> enterBrowserPip(Player player) async {
  final p = player.platform;
  return p is CapyWebPlayer && await p.enterPip();
}

/// Closes the small window, its picture back in the page.
Future<void> leaveBrowserPip() async => CapyWebPlayer._inPip?.leavePip();

JSObject get _document => globalContext.getProperty<JSObject>('document'.toJS);

bool _videoPipEnabled() {
  if (_document.getProperty<JSAny?>('pictureInPictureEnabled'.toJS).dartify() == true) return true;
  // Safari's own way, where the standard one is not there
  final type = globalContext.getProperty<JSObject?>('HTMLVideoElement'.toJS);
  final proto = type?.getProperty<JSObject?>('prototype'.toJS);
  return proto != null && proto.has('webkitSetPresentationMode');
}

bool _moviPipEnabled() => globalContext.has('documentPictureInPicture');

/// The picture of [player]: movi's container while it plays a file, [video] otherwise.
/// [fit] is the app's picture fit ("contain", "cover", "fill", or a shape such as "16:9", whose
/// ratio is [aspect]).
class MoviPicture extends StatelessWidget {
  const MoviPicture({super.key, required this.player, required this.video, required this.fit, this.aspect});

  final Player player;
  final Widget video;
  final String fit;
  final double? aspect;

  @override
  Widget build(BuildContext context) {
    final p = player.platform;
    if (p is! CapyWebPlayer) return video;
    return ListenableBuilder(
      listenable: Listenable.merge([p.moviActive, p.displayAspect]),
      builder: (context, _) {
        if (!p.moviActive.value) return video;
        // A shape of its own (the app's setting), else the picture's where its pixels are not
        // square (a TV channel's 16:9 as 720×480), which movi would show squeezed: the box takes
        // it, and the picture fills the box
        final shape = aspect ?? (fit == 'contain' ? p.displayAspect.value : null);
        p.setFit(shape != null ? 'fill' : (fit == 'cover' || fit == 'fill' ? fit : 'contain'));
        final element = HtmlElementView(viewType: p.viewType);
        // The same widgets whatever the shape: others would make a new platform view, and the
        // <movi-player> taken out of the page with the old one ends its player
        final view = LayoutBuilder(
          builder: (context, box) {
            var w = box.maxWidth, h = box.maxHeight;
            if (shape != null && shape > 0 && w.isFinite && h.isFinite && w > 0 && h > 0) {
              if (w / h > shape) {
                w = h * shape;
              } else {
                h = w / shape;
              }
            }
            return Center(
              child: SizedBox(width: w, height: h, child: element),
            );
          },
        );
        // Text subtitles in the app's own style and place, as over its Video elsewhere: movi's
        // text comes through the player (see capy-movi.js, watchSubtitles)
        final subtitles = switch (video) {
          Video(:final controller, :final subtitleViewConfiguration) when subtitleViewConfiguration.visible =>
            SubtitleView(
              // Its padding is read once: a new one when the controls move it
              key: ValueKey(subtitleViewConfiguration.padding),
              controller: controller,
              configuration: subtitleViewConfiguration,
            ),
          _ => null,
        };
        // The app's own widgets take every touch and click; the picture is only a picture
        return IgnorePointer(
          child: ColoredBox(
            color: const Color(0xFF000000),
            child: Stack(fit: StackFit.expand, children: [view, ?subtitles]),
          ),
        );
      },
    );
  }
}

/// media_kit's [PlatformPlayer] over movi (files) and media_kit's own [WebPlayer] (streams).
class CapyWebPlayer extends PlatformPlayer {
  CapyWebPlayer({required super.configuration, required this.hardware})
    : _video = WebPlayer(configuration: configuration) {
    _container = _createElement('div'.toJS);
    _container.callMethod(
      'setAttribute'.toJS,
      'style'.toJS,
      'width:100%;height:100%;background:#000;overflow:hidden;pointer-events:none'.toJS,
    );
    viewType = 'capy-movi-${_count++}';
    final container = _container;
    ui_web.platformViewRegistry.registerViewFactory(viewType, (int _) => container);
    _listener = ((JSObject e) => _onCapy(e)).toJS;
    _container.callMethod('addEventListener'.toJS, 'capy'.toJS, _listener);
    _forwardVideo();
    unawaited(_watchVideoPip());
    _video.waitForPlayerInitialization.then((_) {
      if (!completer.isCompleted) completer.complete();
    });
  }

  static var _count = 0;

  /// Whether to decode on the device's hardware first; false starts in software, as the app's
  /// decoder setting says.
  final bool hardware;

  /// The browser's own player, for streams and as the fallback.
  final WebPlayer _video;

  /// Whether movi plays what is open; the picture to show follows it.
  final moviActive = ValueNotifier<bool>(false);

  /// The platform view of movi's container.
  late final String viewType;

  late final JSObject _container;
  late final JSFunction _listener;
  JSObject? _host;
  final _subs = <StreamSubscription<dynamic>>[];
  var _disposed = false;

  // What was asked of the one playing now
  Media? _media;
  String? _liveHls; // a live channel in movi (see moviLiveMedia): its HLS, for the <video>
  var _session = 0;
  var _wantPlay = true;
  var _started = false; // movi showed a picture or moved on: its errors are the app's then
  Duration? _from; // where movi is, since it got there: past it, it moves on
  var _fellBack = false; // movi could not open it, the <video> has it
  var _replays = 0; // plays the <video> was asked again, its first called off (see _forwardVideo)
  var _prefsApplied = false;
  var _moviState = 'idle'; // movi's own word for where it is, from its last event

  /// movi's states before the picture moves: the element says "paused" through all of them.
  static const _gettingGoing = {'idle', 'loading', 'ready', 'seeking', 'buffering'};

  // Kept across items and backends
  double _volume = 100;
  double _rate = 1;
  List<String> _preferAudio = const [];
  List<String> _preferSubtitles = const [];
  var _subtitlesOff = false;

  /// What the decode guard last said: why the hardware was left for software, '' while it holds.
  final decoderNote = ValueNotifier<String>('');

  /// The picture's own shape (width over height) where its pixels are not square, as an MPEG-2
  /// stream says; null otherwise. movi draws pixels square: [MoviPicture] gives it this shape.
  final displayAspect = ValueNotifier<double?>(null);

  // -------------------------------------------------------------------------------------------
  // Preferences, from the app's settings (see props_web.dart)

  /// Audio languages to start on, in order: codes as a file writes them ("spa", "es"...).
  void preferAudio(List<String> codes) => _preferAudio = [for (final c in codes) c.trim().toLowerCase()];

  /// Subtitle languages to start on; none means the file's own default.
  void preferSubtitles(List<String> codes) {
    _preferSubtitles = [for (final c in codes) c.trim().toLowerCase()];
    _subtitlesOff = false;
  }

  /// No subtitles unless asked for.
  void preferSubtitlesOff() {
    _subtitlesOff = true;
    _preferSubtitles = const [];
  }

  /// mpv's [name] as far as movi can say, for the stream info; null while the <video> plays.
  String? property(String name) {
    final host = _host;
    if (!moviActive.value || host == null) return null;
    try {
      final info = host.callMethod<JSAny?>('info'.toJS).dartify();
      if (info is Map) return '${info[name] ?? ''}';
    } on Object {
      // A host that went meanwhile
    }
    return '';
  }

  /// movi's objectfit: contain, cover, fill.
  void setFit(String fit) {
    try {
      _host?.callMethod('setFit'.toJS, fit.toJS);
    } on Object {
      // Not there yet: the next one takes the fit it is given
    }
  }

  // -------------------------------------------------------------------------------------------
  // Picture in picture (see Pip): the <video> in the browser's small window, or movi's canvas in
  // its own (Document Picture-in-Picture), which takes movi's controls there too

  /// The player whose picture is in a small window now.
  static CapyWebPlayer? _inPip;

  var _videoPip = false, _moviPip = false;
  var _leavingVideoPip = false; // closed by the app, not by its viewer

  /// The <video>, once media_kit has made it: its Video widget finds it the same way.
  JSObject? _videoElement;

  /// Opens the small window: movi's while movi plays, the <video>'s otherwise. False where the
  /// browser would not: no such window here for this player (movi's outside Chrome and Edge on a
  /// computer), not asked by a tap or a key, or nothing to show yet.
  Future<bool> enterPip() async {
    try {
      if (moviActive.value) {
        final host = _host;
        if (host == null || !_moviPipEnabled()) return false;
        return (await host.callMethod<JSPromise<JSBoolean>>('pip'.toJS, true.toJS).toDart).toDart;
      }
      final video = _videoElement;
      if (video == null) return false;
      if (_document.getProperty<JSAny?>('pictureInPictureEnabled'.toJS).dartify() == true) {
        await video.callMethod<JSPromise<JSAny?>>('requestPictureInPicture'.toJS).toDart;
        return true;
      }
      if (video.has('webkitSetPresentationMode')) {
        video.callMethod('webkitSetPresentationMode'.toJS, 'picture-in-picture'.toJS);
        return true;
      }
    } on Object catch (e) {
      debugPrint('picture in picture: not opened ($e)');
    }
    return false;
  }

  /// Closes the small window, its picture back in the page.
  Future<void> leavePip() async {
    try {
      if (_moviPip) await _host?.callMethod<JSPromise<JSBoolean>>('pip'.toJS, false.toJS).toDart;
      if (_videoPip) await _leaveVideoPip();
    } on Object catch (e) {
      debugPrint('picture in picture: not closed ($e)');
    }
  }

  Future<void> _leaveVideoPip() async {
    final video = _videoElement;
    if (!_videoPip || video == null) return;
    _leavingVideoPip = true;
    try {
      final inPip = _document.getProperty<JSAny?>('pictureInPictureElement'.toJS);
      if (inPip.strictEquals(video).toDart) {
        await _document.callMethod<JSPromise<JSAny?>>('exitPictureInPicture'.toJS).toDart;
      } else if (video.getProperty<JSAny?>('webkitPresentationMode'.toJS).dartify() == 'picture-in-picture') {
        video.callMethod('webkitSetPresentationMode'.toJS, 'inline'.toJS);
      }
    } finally {
      _leavingVideoPip = false;
    }
  }

  Future<void> _watchVideoPip() async {
    await _video.waitForPlayerInitialization;
    final id = await _video.handle;
    final instances = globalContext.getProperty<JSObject?>(r'$com.alexmercerind.media_kit.instances'.toJS);
    final video = instances?.getProperty<JSObject?>(id.toJS);
    if (video == null || _disposed) return;
    _videoElement = video;
    void on(String name, void Function() then) =>
        video.callMethod('addEventListener'.toJS, name.toJS, ((JSAny _) => then()).toJS);
    on('enterpictureinpicture', () => _setVideoPip(true));
    on('leavepictureinpicture', () => _setVideoPip(false));
    // Safari's own way, on an iPhone
    on('webkitpresentationmodechanged', () {
      _setVideoPip(video.getProperty<JSAny?>('webkitPresentationMode'.toJS).dartify() == 'picture-in-picture');
    });
  }

  void _setVideoPip(bool on) {
    if (_videoPip == on) return;
    _videoPip = on;
    _tellPip(closed: !on && !_leavingVideoPip);
  }

  void _setMoviPip(bool on, {bool closed = false}) {
    if (_moviPip == on) return;
    _moviPip = on;
    _tellPip(closed: closed);
  }

  /// Keeps [Pip.active] in step. A window its viewer closed while away from the page (on another
  /// tab, another program) is done watching for now, as Android's: the player screen pauses then.
  /// Closed with the browser's "back to tab" the page is on screen again, and it plays on.
  void _tellPip({bool closed = false}) {
    final on = _videoPip || _moviPip;
    if (on) {
      _inPip = this;
      Pip.active.value = true;
      return;
    }
    if (!identical(_inPip, this)) return;
    _inPip = null;
    Pip.active.value = false;
    if (!closed) return;
    // "Back to tab" brings the page back a moment after the window has gone
    Future<void>.delayed(const Duration(milliseconds: 400), () {
      if (_disposed || _document.getProperty<JSAny?>('hidden'.toJS).dartify() != true) return;
      Pip.onClosed?.call();
    });
  }

  // -------------------------------------------------------------------------------------------
  // Opening

  /// movi's host, once its script has loaded; null where it did not (no WebCodecs, an old
  /// browser, the file missing): the <video> plays everything then.
  Future<JSObject?> _ensureHost() async {
    if (_host != null) return _host;
    try {
      await _whenDefined('movi-player'.toJS).toDart.timeout(const Duration(seconds: 10));
      for (var i = 0; i < 100; i++) {
        final api = globalContext.getProperty<JSAny?>('capyMovi'.toJS);
        if (!api.isUndefinedOrNull) {
          return _host = (api as JSObject).callMethod<JSObject>('create'.toJS, _container);
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    } on Object catch (e) {
      debugPrint('movi: not available ($e); files play in <video>');
    }
    return null;
  }

  /// A file movi should read: anything but an HLS or DASH manifest, which the browser's player
  /// streams (and which movi was not measured on), or an Xtream live channel. Those stay with the
  /// <video> unless the player screen asks for movi (see [moviLiveMedia]): the browser's own
  /// player starts a channel sooner and decodes it with less of the device.
  static bool _isFile(String uri) {
    final path = (Uri.tryParse(uri)?.path ?? uri).toLowerCase();
    // Through the proxy the stream's own address is in its query
    final inner = Uri.tryParse(uri)?.queryParameters['u'];
    final innerPath = inner == null ? '' : (Uri.tryParse(inner)?.path ?? inner).toLowerCase();
    bool stream(String p) => p.endsWith('.m3u8') || p.endsWith('.m3u') || p.endsWith('.mpd') || p.startsWith('/live/');
    return !stream(path) && !stream(innerPath);
  }

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    if (_disposed) return;
    final session = ++_session;
    final Media? media = switch (playable) {
      Media m => m,
      Playlist(:final medias, :final index) when medias.isNotEmpty => medias[index.clamp(0, medias.length - 1)],
      _ => null,
    };
    _media = media;
    _wantPlay = play;
    _replays = 0;
    _started = false;
    _from = null;
    _fellBack = false;
    _prefsApplied = false;
    decoderNote.value = '';
    if (media == null) return stop();
    final live = media.extras?[_liveExtra];
    _liveHls = live is String && live.isNotEmpty ? live : null;

    final host = _liveHls != null || _isFile(media.uri) ? await _ensureHost() : null;
    if (session != _session || _disposed) return;
    if (host == null) return _openVideo(_videoMedia(media), play: play);

    // movi: the <video> lets go first, and nothing it says from now on counts. Its small window
    // too: movi's own opens only from a tap or a key
    unawaited(_leaveVideoPip().catchError((Object _) {}));
    moviActive.value = true;
    if (_video.state.playlist.medias.isNotEmpty) await _video.stop();
    _reset(Playlist([media]));
    _moviState = 'idle';
    _setBuffering(true);
    _setPlaying(play);
    try {
      host.callMethod('setVolume'.toJS, (_volume / 100).toJS);
      host.callMethod('setRate'.toJS, _rate.toJS);
      host.callMethod(
        'open'.toJS,
        media.uri.toJS,
        {'start': (media.start?.inMilliseconds ?? 0) / 1000, 'hardware': hardware, 'paused': !play}.jsify(),
      );
    } on Object catch (e) {
      debugPrint('movi: open failed ($e); trying <video>');
      return _openVideo(_videoMedia(media), play: play);
    }
  }

  /// What the <video> plays in movi's place: the same file, or a live channel's HLS. From then on
  /// the channel is not movi's.
  Media _videoMedia(Media media) {
    final hls = _liveHls;
    if (hls == null) return media;
    _liveHls = null;
    return Media(hls, httpHeaders: media.httpHeaders);
  }

  Future<void> _openVideo(Media media, {required bool play, Duration at = Duration.zero}) async {
    final session = _session;
    _host?.callMethod('close'.toJS); // its small window with it
    _setMoviPip(false);
    moviActive.value = false;
    _reset(Playlist([media]));
    if (_video.state.volume != _volume) await _video.setVolume(_volume);
    await _video.open(media, play: play);
    if (_rate != 1) await _video.setRate(_rate);
    if (at <= Duration.zero) return;
    // It seeks once it knows the length
    try {
      if (_video.state.duration <= Duration.zero) await _video.stream.duration.firstWhere((d) => d > Duration.zero);
    } on StateError {
      return; // closed meanwhile
    }
    if (session == _session && !_disposed && !moviActive.value) await _video.seek(at);
  }

  /// Back to nothing, as media_kit's players do on opening, with what carries over.
  void _reset(Playlist playlist) {
    displayAspect.value = null;
    state = PlayerState().copyWith(
      volume: _volume,
      rate: _rate,
      pitch: state.pitch,
      playlistMode: state.playlistMode,
      audioDevice: state.audioDevice,
      audioDevices: state.audioDevices,
      playlist: playlist,
    );
    _add(playlistController, playlist);
    _add(playingController, false);
    _add(completedController, false);
    _add(positionController, Duration.zero);
    _add(durationController, Duration.zero);
    _add(bufferingController, false);
    _add(bufferController, Duration.zero);
    _add(audioParamsController, const AudioParams());
    _add(videoParamsController, const VideoParams());
    _add(trackController, Track());
    _add(tracksController, Tracks());
    _add(widthController, null);
    _add(heightController, null);
    _add(subtitleController, const ['', '']);
  }

  // -------------------------------------------------------------------------------------------
  // What movi says

  void _onCapy(JSObject event) {
    if (_disposed || !moviActive.value) return;
    final raw = event.getProperty<JSAny?>('detail'.toJS).dartify();
    if (raw is! Map) return;
    final d = {for (final e in raw.entries) '${e.key}': e.value};
    final type = d['type'] as String? ?? '';
    final s = d['state'] as String? ?? 'idle';

    if (d['pip'] case final bool pip) _setMoviPip(pip, closed: d['closed'] == true);
    // Said between two elements, maybe: nothing else in it is the film's
    if (type == 'pip') return;
    if (type == 'subtitle') {
      // The cue on screen now, its lines as lines; '' for none
      final text = d['subtitle'] as String? ?? '';
      final lines = [text, ''];
      state = state.copyWith(subtitle: lines);
      _add(subtitleController, lines);
      return;
    }
    if (type == 'decoder') {
      final why = d['why'] as String? ?? '';
      if (why.isNotEmpty) {
        decoderNote.value = why;
        _add(logController, PlayerLog(prefix: 'movi', level: 'info', text: 'software decoding: $why'));
      }
      return; // the new element has nothing to say yet
    }
    if (type == 'error') {
      final message = d['message'] as String? ?? 'error';
      // It never opened: the <video> gets a try, as the app played files before
      final media = _media;
      if (!_started && !_fellBack && media != null) {
        _fellBack = true;
        debugPrint('movi: could not open the file ($message); trying <video>');
        // Where it resumes, which was asked of movi: from the start, its saved place would be lost
        final at = _liveHls == null ? state.position : Duration.zero;
        unawaited(_openVideo(_videoMedia(media), play: _wantPlay, at: at));
        return;
      }
      _setBuffering(false);
      _setPlaying(false);
      _add(errorController, message);
      // A live channel does not end: movi says so when the connection dropped or the provider
      // stopped sending. Said as an end, the player screen opens it again at once, as it does
      // for mpv, instead of waiting for the picture to count as frozen
      if (_liveHls != null && !state.completed) {
        state = state.copyWith(completed: true);
        _add(completedController, true);
      }
      return;
    }

    if (d['tracks'] case final Map tracks) _setTracks(tracks);

    // A new element with nothing read yet reports a zero time: not where the film is
    final loaded = s != 'idle' && s != 'loading';
    final w = (d['w'] as num?)?.toInt() ?? 0, h = (d['h'] as num?)?.toInt() ?? 0;
    final dar = (d['dar'] as num?)?.toDouble() ?? 0;
    if (w > 0 && h > 0 && (w != state.width || h != state.height)) {
      state = state.copyWith(width: w, height: h);
      _add(widthController, w);
      _add(heightController, h);
    }
    if (w > 0 && h > 0) {
      // Its shape where its pixels are not square (a TV channel's 16:9 sent as 720×480), which
      // movi draws square: the size it is shown at, as mpv gives it (dwidth)
      final shape = dar > 0 ? dar : w / h;
      final dw = (h * shape).round();
      final was = state.videoParams;
      if (was.w != w || was.h != h || was.dw != dw) {
        final params = VideoParams(w: w, h: h, dw: dw, dh: h, aspect: shape);
        state = state.copyWith(videoParams: params);
        _add(videoParamsController, params);
      }
      final own = dar > 0 ? dar : null;
      if (displayAspect.value != own) displayAspect.value = own;
    }
    final duration = _secs(d['duration']);
    if (duration > Duration.zero && duration != state.duration) {
      state = state.copyWith(duration: duration);
      _add(durationController, duration);
    }
    // Under way once it shows a picture, or its time moves on from where it opened (a file with
    // sound only). Not by its size, which its header says before anything plays, nor by the place
    // it is going to: movi may still fail then, and the <video> has its try
    final position = _secs(d['t']);
    _from = loaded && d['landed'] == true ? _from ?? position : null;
    final frames = (d['frames'] as num?)?.toInt() ?? 0;
    final starts =
        !_started && loaded && (frames > 0 || position - (_from ?? position) > const Duration(milliseconds: 500));
    if (starts) _started = true;
    if (loaded) {
      if (position != state.position || starts) {
        state = state.copyWith(position: position);
        // Told once it is under way: the player screen takes a time as a film that started
        if (_started) _add(positionController, position);
      }
      final buffer = _secs(d['buffered']);
      if (buffer != state.buffer) {
        state = state.copyWith(buffer: buffer);
        _add(bufferController, buffer);
      }
    }

    _moviState = s;
    final ended = type == 'ended' || d['ended'] == true || s == 'ended';
    // movi says "paused" until the picture moves. mpv and the <video> say "playing" from the
    // moment they are asked to, and the screen draws its pause button and spinner from that:
    // a play button through the whole load reads as a film that stopped.
    _setPlaying(!ended && (d['paused'] != true || (_wantPlay && _gettingGoing.contains(s))));
    if (ended != state.completed) {
      state = state.copyWith(completed: ended);
      _add(completedController, ended);
    }
    _setBuffering(!ended && (s == 'loading' || s == 'buffering' || s == 'seeking' || (s == 'idle' && !_started)));

    final volume = ((d['volume'] as num?)?.toDouble() ?? _volume / 100) * 100;
    if ((volume - state.volume).abs() > 0.01) {
      state = state.copyWith(volume: volume);
      _add(volumeController, volume);
    }
    final rate = (d['rate'] as num?)?.toDouble() ?? _rate;
    if ((rate - state.rate).abs() > 0.001) {
      state = state.copyWith(rate: rate);
      _add(rateController, rate);
    }
  }

  void _setBuffering(bool on) {
    if (on == state.buffering) return;
    state = state.copyWith(buffering: on);
    _add(bufferingController, on);
  }

  void _setPlaying(bool on) {
    if (on == state.playing) return;
    state = state.copyWith(playing: on);
    _add(playingController, on);
  }

  void _setTracks(Map raw) {
    List<Map<String, Object?>> list(Object? v) => [
      if (v is List)
        for (final t in v)
          if (t is Map) {for (final e in t.entries) '${e.key}': e.value},
    ];
    String? text(Object? v) => v is String && v.isNotEmpty ? v : null;
    final audioRaw = list(raw['audio']), subsRaw = list(raw['subtitles']);
    final audio = [
      for (final t in audioRaw)
        AudioTrack(
          '${(t['id'] as num?)?.toInt()}',
          text(t['title']),
          text(t['language']),
          codec: text(t['codec']),
          channelscount: (t['channels'] as num?)?.toInt(),
        ),
    ];
    final subtitles = [
      for (final t in subsRaw)
        SubtitleTrack('${(t['id'] as num?)?.toInt()}', text(t['title']), text(t['language']), codec: text(t['codec'])),
    ];
    final audioOn = (raw['audioOn'] as num?)?.toInt(), subtitleOn = (raw['subtitleOn'] as num?)?.toInt();
    final tracks = Tracks(
      video: [VideoTrack.auto(), VideoTrack.no()],
      audio: [AudioTrack.auto(), AudioTrack.no(), ...audio],
      subtitle: [SubtitleTrack.auto(), SubtitleTrack.no(), ...subtitles],
    );
    final track = Track(
      video: VideoTrack.auto(),
      audio: audio.firstWhere((t) => t.id == '$audioOn', orElse: AudioTrack.auto),
      subtitle: subtitles.firstWhere((t) => t.id == '$subtitleOn', orElse: SubtitleTrack.no),
    );
    state = state.copyWith(tracks: tracks, track: track);
    _add(tracksController, tracks);
    _add(trackController, track);
    // The sound heard: its channels and rate, for the stream info ("5.1 · 48 kHz")
    final on = audioRaw.where((t) => (t['id'] as num?)?.toInt() == audioOn).firstOrNull;
    if (on != null) {
      final params = AudioParams(
        sampleRate: (on['sampleRate'] as num?)?.toInt(),
        channelCount: (on['channels'] as num?)?.toInt(),
      );
      if (params != state.audioParams) {
        state = state.copyWith(audioParams: params);
        _add(audioParamsController, params);
      }
    }
    if (!_prefsApplied && audio.isNotEmpty) {
      _prefsApplied = true;
      _applyPreferences(audioRaw, subsRaw, audioOn, subtitleOn);
    }
  }

  /// The languages the app's settings ask for, once per item, as mpv's alang and slang do.
  void _applyPreferences(
    List<Map<String, Object?>> audio,
    List<Map<String, Object?>> subtitles,
    int? audioOn,
    int? subtitleOn,
  ) {
    int? match(List<Map<String, Object?>> tracks, List<String> codes) {
      for (final code in codes) {
        for (final t in tracks) {
          if ((t['language'] as String? ?? '').toLowerCase() == code) return (t['id'] as num?)?.toInt();
        }
      }
      return null;
    }

    final host = _host;
    if (host == null) return;
    final a = match(audio, _preferAudio);
    if (a != null && a != audioOn) host.callMethod('selectAudio'.toJS, a.toJS);
    if (_subtitlesOff) {
      if (subtitleOn != null) host.callMethodVarArgs('selectSubtitle'.toJS, [null]);
    } else {
      final s = match(subtitles, _preferSubtitles);
      if (s != null && s != subtitleOn) host.callMethod('selectSubtitle'.toJS, s.toJS);
    }
  }

  static Duration _secs(Object? v) =>
      v is num && v.isFinite && v > 0 ? Duration(microseconds: (v * 1e6).round()) : Duration.zero;

  void _add<T>(StreamController<T> c, T value) {
    if (!c.isClosed) c.add(value);
  }

  // -------------------------------------------------------------------------------------------
  // What the <video> says, while it plays

  void _forwardVideo() {
    final s = _video.stream;
    void on<T>(Stream<T> stream, StreamController<T> to) {
      _subs.add(
        stream.listen((v) {
          if (moviActive.value || _disposed) return;
          state = _video.state;
          _add(to, v);
        }),
      );
    }

    on(s.playlist, playlistController);
    on(s.playing, playingController);
    on(s.completed, completedController);
    on(s.position, positionController);
    on(s.duration, durationController);
    on(s.volume, volumeController);
    on(s.rate, rateController);
    on(s.pitch, pitchController);
    on(s.buffering, bufferingController);
    on(s.bufferingPercentage, bufferingPercentageController);
    on(s.buffer, bufferController);
    on(s.playlistMode, playlistModeController);
    on(s.shuffle, shuffleController);
    on(s.audioParams, audioParamsController);
    on(s.videoParams, videoParamsController);
    on(s.audioBitrate, audioBitrateController);
    on(s.audioDevice, audioDeviceController);
    on(s.audioDevices, audioDevicesController);
    on(s.track, trackController);
    on(s.tracks, tracksController);
    on(s.width, widthController);
    on(s.height, heightController);
    on(s.subtitle, subtitleController);
    on(s.log, logController);
    _subs.add(
      s.error.listen((message) {
        if (moviActive.value || _disposed) return;
        // A play() the browser called off: media_kit's Video takes the <video>'s view out of the
        // page while the new stream's size is unknown and puts it back once known, and a play()
        // under way when it went is called off. Not the stream's fault: it is asked again once
        // the view is back, while the viewer still wants it to play. Taken for an error, the
        // channel showed "not playing" now and then on zapping, more often after movi had it
        if (_interrupted.hasMatch(message)) {
          if (_wantPlay && _replays++ < 3) {
            final session = _session;
            Future<void>.delayed(const Duration(milliseconds: 300), () {
              if (session == _session && !_disposed && !moviActive.value && _wantPlay) unawaited(_video.play());
            });
          }
          return;
        }
        state = _video.state;
        _add(errorController, message);
      }),
    );
  }

  /// What a browser says of a play() it called off (Chrome, Firefox, Safari): an AbortError.
  static final _interrupted = RegExp('interrupted|aborted', caseSensitive: false);

  // -------------------------------------------------------------------------------------------
  // Controls

  void _call(String name, [JSAny? arg]) {
    try {
      if (arg == null) {
        _host?.callMethod(name.toJS);
      } else {
        _host?.callMethod(name.toJS, arg);
      }
    } on Object {
      // A host that went meanwhile
    }
  }

  @override
  Future<void> play() async {
    _wantPlay = true;
    if (!moviActive.value) return _video.play();
    _call('play');
    // Still loading, movi says nothing until it gets going: the button answers the tap now
    if (_gettingGoing.contains(_moviState)) _setPlaying(true);
  }

  @override
  Future<void> pause() async {
    _wantPlay = false;
    if (!moviActive.value) return _video.pause();
    _call('pause');
    if (_gettingGoing.contains(_moviState)) _setPlaying(false);
  }

  @override
  Future<void> playOrPause() => state.playing ? pause() : play();

  @override
  Future<void> seek(Duration duration) async {
    if (!moviActive.value) return _video.seek(duration);
    // Said at once while it opens: left before it starts, its place is kept, and not as the start
    if (!_started) state = state.copyWith(position: duration);
    _call('seek', (duration.inMilliseconds / 1000).toJS);
  }

  @override
  Future<void> setVolume(double volume) async {
    _volume = volume.clamp(0, 100).toDouble();
    if (!moviActive.value) return _video.setVolume(_volume);
    _call('setVolume', (_volume / 100).toJS);
  }

  @override
  Future<void> setRate(double rate) async {
    _rate = rate;
    if (!moviActive.value) return _video.setRate(rate);
    _call('setRate', rate.toJS);
  }

  @override
  Future<void> setAudioTrack(AudioTrack track) async {
    if (!moviActive.value) return _video.setAudioTrack(track);
    final id = int.tryParse(track.id);
    if (id != null) _call('selectAudio', id.toJS);
  }

  @override
  Future<void> setSubtitleTrack(SubtitleTrack track) async {
    if (!moviActive.value) {
      // Before anything opened (the settings' "off"): a preference, for whichever plays
      if (track.id == 'no' && state.playlist.medias.isEmpty) _subtitlesOff = true;
      return _video.setSubtitleTrack(track);
    }
    if (track.id == 'no') {
      _host?.callMethodVarArgs('selectSubtitle'.toJS, [null]);
      return;
    }
    final id = int.tryParse(track.id);
    if (id != null) _call('selectSubtitle', id.toJS);
  }

  @override
  Future<void> setVideoTrack(VideoTrack track) async {
    if (!moviActive.value) return _video.setVideoTrack(track);
  }

  @override
  Future<void> stop() async {
    _session++;
    _media = null;
    _liveHls = null;
    if (moviActive.value) {
      _call('close'); // its small window with it
      _setMoviPip(false);
      _reset(const Playlist([]));
      return;
    }
    await _video.stop();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    if (_videoPip) unawaited(_leaveVideoPip().catchError((Object _) {}));
    _videoPip = _moviPip = false;
    _tellPip();
    _disposed = true;
    _session++;
    _call('close');
    try {
      _container.callMethod('removeEventListener'.toJS, 'capy'.toJS, _listener);
    } on Object {
      // Gone with the page
    }
    for (final s in _subs) {
      await s.cancel();
    }
    try {
      await _video.dispose();
    } on Object {
      // Already let go
    }
    // moviActive, decoderNote and displayAspect are left to the garbage collector: the player
    // screen's picture may still listen while its route animates away
    await super.dispose();
  }

  // The rest is the <video>'s: a playlist of one, as the app uses it

  @override
  Future<void> add(Media media) => _video.add(media);

  @override
  Future<void> remove(int index) => _video.remove(index);

  @override
  Future<void> next() => _video.next();

  @override
  Future<void> previous() => _video.previous();

  @override
  Future<void> jump(int index) => _video.jump(index);

  @override
  Future<void> move(int from, int to) => _video.move(from, to);

  @override
  Future<void> setPlaylistMode(PlaylistMode playlistMode) => _video.setPlaylistMode(playlistMode);

  @override
  Future<void> setPitch(double pitch) => _video.setPitch(pitch);

  @override
  Future<void> setShuffle(bool shuffle) => _video.setShuffle(shuffle);

  @override
  Future<void> setAudioDevice(AudioDevice audioDevice) => _video.setAudioDevice(audioDevice);

  @override
  Future<Uint8List?> screenshot({String? format = 'image/jpeg', bool includeLibassSubtitles = false}) async {
    if (moviActive.value) return null;
    return _video.screenshot(format: format, includeLibassSubtitles: includeLibassSubtitles);
  }

  /// The <video>'s: media_kit's Video widget finds its element by it.
  @override
  Future<int> get handle => _video.handle;
}
