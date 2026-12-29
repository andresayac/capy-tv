// What keeps a computer awake for a recording and wakes it for one: on Windows these ask the
// system itself; elsewhere they do nothing. Either way they never throw.
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:iptv_player/player/power.dart';

void main() {
  test('keeping the computer awake, and letting it sleep again, is asked without fail', () {
    keepSystemAwake(true);
    keepSystemAwake(true); // said once only
    keepSystemAwake(false);
  });

  test('a recording and a player each keep the computer awake on their own', () {
    // What a player's wakelock sets: it gives back what was set before
    final set = DynamicLibrary.open('kernel32.dll')
        .lookupFunction<Uint32 Function(Uint32), int Function(int)>('SetThreadExecutionState');
    const continuous = 0x80000000, display = 2;
    addTearDown(() => set(continuous));
    set(continuous | display); // a film plays
    keepSystemAwake(true); // a recording starts
    expect(set(continuous | display), continuous | display);
    keepSystemAwake(false); // and ends: the film goes on
    expect(set(continuous), continuous | display);
  }, skip: Platform.isWindows ? false : 'Windows only');

  test('a wake-up is set, moved and taken back without fail', () {
    final at = DateTime.now().add(const Duration(hours: 6));
    wakeSystemAt(at);
    wakeSystemAt(at.add(const Duration(minutes: 30)));
    wakeSystemAt(null);
  });
}
