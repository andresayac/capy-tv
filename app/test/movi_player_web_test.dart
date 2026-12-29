// The browser's player with a pretend movi host: when a file movi cannot play goes to the <video>,
// where in it, and when the player screen is told it started. In a browser only:
//   flutter test --platform chrome test/movi_player_web_test.dart
// or, where that harness does not load, as a page of its own whose console says how it went:
//   flutter build web --profile -t test/movi_player_web_test.dart
@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter_test/flutter_test.dart';
import 'package:iptv_player/player/movi_player_web.dart';
import 'package:media_kit/media_kit.dart';

@JS('eval')
external JSAny? _eval(String code);

void main() {
  late CapyWebPlayer player;
  late List<Duration> positions;

  setUp(() async {
    _eval('''
      if (!customElements.get('movi-player')) customElements.define('movi-player', class extends HTMLElement {});
      window.calls = [];
      window.capyMovi = { create: (box) => { window.moviBox = box; return new Proxy({}, {
        get: (_, name) => (...a) => { window.calls.push([name, ...a.slice(0, 1)].join(' ')); return null; } }); } };
    ''');
    player = CapyWebPlayer(configuration: const PlayerConfiguration(), hardware: true);
    positions = [];
    final sub = player.stream.position.listen(positions.add);
    addTearDown(() async {
      await sub.cancel();
      await player.dispose();
    });
    await player.open(Media('http://127.0.0.1:1/film.mkv'));
    await Future<void>.delayed(Duration.zero);
    positions.clear(); // the zero that opening says
  });

  /// movi says [detail] (JavaScript), over what a film with its header read says.
  Future<void> say(String detail) async {
    _eval('''window.moviBox.dispatchEvent(new CustomEvent('capy', { detail: { type: 'progress', state: 'ready', t: 0,
      duration: 7200, buffered: 0, paused: true, ended: false, w: 1920, h: 1080, frames: 0, landed: true, volume: 1,
      rate: 1, ...$detail } }))''');
    await Future<void>.delayed(Duration.zero);
  }

  List<String> calls() =>
      (globalContext.getProperty<JSArray<JSString>>('calls'.toJS)).toDart.map((c) => c.toDart).toList();

  test('its header read and no picture shown: an error gives it to the <video>', () async {
    await say("{ state: 'loading' }");
    expect(player.state.width, 1920);
    await say("{ type: 'error', message: 'Playback Error' }");
    expect(player.moviActive.value, isFalse);
    expect(calls(), contains('close'));
  });

  test('resuming: the place it is going to is kept, and is no start', () async {
    await say("{ state: 'loading' }");
    await player.seek(const Duration(hours: 1));
    expect(player.state.position, const Duration(hours: 1));
    await say("{ state: 'seeking', t: 3600, landed: false }");
    expect(positions, isEmpty);
    expect(player.state.position, const Duration(hours: 1));
  });

  test('the <video> goes on to where movi was going', () async {
    // Ten seconds of silence, which any browser opens
    final file = _eval('''(() => {
      const rate = 8000, size = rate * 10, v = new DataView(new ArrayBuffer(44 + size));
      const text = (at, s) => [...s].forEach((c, i) => v.setUint8(at + i, c.charCodeAt(0)));
      text(0, 'RIFF'); v.setUint32(4, 36 + size, true); text(8, 'WAVEfmt '); v.setUint32(16, 16, true);
      v.setUint16(20, 1, true); v.setUint16(22, 1, true); v.setUint32(24, rate, true); v.setUint32(28, rate, true);
      v.setUint16(32, 1, true); v.setUint16(34, 8, true); text(36, 'data'); v.setUint32(40, size, true);
      new Uint8Array(v.buffer, 44).fill(128);
      return URL.createObjectURL(new Blob([v], { type: 'audio/wav' }));
    })()''');
    await player.open(Media((file! as JSString).toDart), play: false);
    await say("{ state: 'loading' }");
    await player.seek(const Duration(seconds: 6));
    await say("{ type: 'error', message: 'Playback Error' }");
    expect(player.moviActive.value, isFalse);
    await player.stream.position
        .firstWhere((p) => p >= const Duration(seconds: 6))
        .timeout(const Duration(seconds: 10));
  });

  test("once it shows a picture it started, and an error is the app's", () async {
    final errors = <String>[];
    final sub = player.stream.error.listen(errors.add);
    addTearDown(sub.cancel);
    await say("{ state: 'playing', paused: false, t: 3600, frames: 3 }");
    expect(positions, [const Duration(hours: 1)]);
    await say("{ type: 'error', message: 'Playback Error' }");
    expect(player.moviActive.value, isTrue);
    expect(errors, ['Playback Error']);
  });

  test('sound with no picture starts as its time moves on', () async {
    await say("{ state: 'playing', paused: false, t: 3600 }");
    expect(positions, isEmpty);
    await say("{ state: 'playing', paused: false, t: 3601 }");
    expect(positions, [const Duration(seconds: 3601)]);
  });
}
