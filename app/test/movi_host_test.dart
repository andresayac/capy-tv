// The browser's file player (web/movi/capy-movi.js), with a pretend movi, in Node: when it gives a
// film to the software decoder, and where in the film that one starts. Skipped without Node.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final hasNode = () {
    try {
      return Process.runSync('node', ['--version']).exitCode == 0;
    } on ProcessException {
      return false;
    }
  }();

  Future<Map<String, dynamic>> run(String which) async {
    final r = await Process.run('node', ['test/support/movi_host.mjs', 'web/movi/capy-movi.js', which]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    return jsonDecode(r.stdout as String) as Map<String, dynamic>;
  }

  final skip = hasNode ? null : 'Node is not installed';

  group('taken over by the software decoder', () {
    test('a film being resumed goes on to its place, not to the start', () async {
      final refused = await run('resumedThenRefused');
      expect(refused, {'mode': 'software', 'startat': '3599', 'goingTo': 3600, 'landed': false});
      expect(await run('openedThereThenBroken'), {'mode': 'software', 'startat': '3599'});
    });

    test('a jump under way goes where it was going', () async {
      expect(await run('jumpedThenBroken'), {'mode': 'software', 'startat': '1799'});
    });

    test('once there, it goes on from where it is', () async {
      expect(await run('landedThenBroken'), {'mode': 'software', 'startat': '3659'});
    });

    test('another film starts at its own start', () async {
      expect(await run('anotherFilm'), {'mode': 'software', 'startat': null});
    });
  }, skip: skip);

  group('a picture that stands still', () {
    test('on a page nobody sees is no fault: the film stays on the hardware', () async {
      expect(await run('hiddenPage'), {'mode': 'hardware', 'startat': null, 'hidden': 'hardware', 'back': 'hardware'});
    });

    test('on screen, in its small window, or once back, is', () async {
      expect((await run('stuckOnScreen'))['mode'], 'software');
      expect((await run('stuckInSmallWindow'))['mode'], 'software');
      expect((await run('stuckOnceBack'))['mode'], 'software');
    });
  }, skip: skip);

  test('the app is told what was shown apart from what the header says', () async {
    final r = await run('headerRead');
    expect(r['read'], {'w': 1920, 'frames': 0});
    expect(r['playing'], {'frames': 24, 'landed': true});
  }, skip: skip);
}
