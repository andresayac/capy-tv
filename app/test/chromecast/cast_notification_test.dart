// The phone's notification while it casts: where it says the TV is.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptv_player/chromecast/cast_discovery.dart';
import 'package:iptv_player/chromecast/cast_session.dart';
import 'package:iptv_player/chromecast/chromecast_service.dart';
import 'package:iptv_player/data/library.dart';
import 'package:iptv_player/player/background_play.dart';
import 'package:iptv_player/player/play.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_cast_receiver.dart';

Future<void> _eventually(bool Function() check, String what) async {
  final end = DateTime.now().add(const Duration(seconds: 20)); // slow under the whole suite
  while (!check()) {
    if (DateTime.now().isAfter(end)) fail('$what did not happen in time');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  HttpOverrides.global = null; // real sockets
  const channel = MethodChannel('iptv_player/media');

  test('a seek while the TV is paused moves the notification too', () async {
    SharedPreferences.setMockInitialValues({});
    final shown = <({bool playing, int position})>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'show') {
        shown.add((playing: call.arguments['playing'] as bool, position: call.arguments['position'] as int));
      }
      return true;
    });
    BackgroundPlay.availableForTests = true;
    addTearDown(() {
      BackgroundPlay.availableForTests = null;
      messenger.setMockMethodCallHandler(channel, null);
    });
    final (fake, why) = await FakeCastReceiver.start();
    if (fake == null) return markTestSkipped(why);
    addTearDown(fake.close);
    addTearDown(ChromecastService.instance.stop);
    final cast = await ChromecastService.instance.cast(
      ChromecastDevice(id: 'fake', name: 'Fake TV', host: '127.0.0.1', port: fake.port),
      const PlayItem(
        url: 'http://provider.test/movie/user/pass/1.mp4',
        title: 'Film',
        ref: MediaRef(kind: MediaKind.movie, id: '1', title: 'Film'),
      ),
      words: (castingTo: 'Casting to Fake TV', labels: const {}),
    );
    await _eventually(() => cast.status.value.phase == CastPhase.playing, 'playing');
    await cast.session.pause();
    await _eventually(() => shown.isNotEmpty && !shown.last.playing, 'the pause in the notification');

    // The TV answers PAUSED again, at the new place: nothing else changes
    await cast.session.seek(const Duration(minutes: 10));
    await _eventually(() => shown.last.position == 600000, 'the seek in the notification');
    expect(shown.last.playing, isFalse);

    // Then it moves on by itself: not told at each of the ticks of what plays
    await cast.session.play();
    await _eventually(() => shown.last.playing, 'playing in the notification');
    final told = shown.length;
    var ticks = 0;
    void tick() => ticks++;
    cast.status.addListener(tick);
    await _eventually(() => ticks >= 3, 'the position moving');
    cast.status.removeListener(tick);
    expect(shown, hasLength(told));
  });
}
