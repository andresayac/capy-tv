// A film in TS as the DASH a Cast receiver plays: every frame of it, once and at its time, and each
// segment the same whether asked for in order or on its own.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:iptv_player/chromecast/ts_film.dart';

/// [name] of test/fixtures with [nulls] empty packets after each of its own, as a file of a constant
/// bitrate has: enough of them to be read in several blocks.
Uint8List _file(String name, {int nulls = 11}) {
  final bytes = File('test/fixtures/$name').readAsBytesSync();
  final out = BytesBuilder();
  final empty = Uint8List(188)..setAll(0, [0x47, 0x1f, 0xff, 0x10]);
  for (var i = 0; i + 188 <= bytes.length; i += 188) {
    out.add(Uint8List.sublistView(bytes, i, i + 188));
    for (var n = 0; n < nulls; n++) {
      out.add(empty);
    }
  }
  return out.takeBytes();
}

Future<TsFilm> _open(Uint8List file, {List<String> languages = const [], void Function(int start, int end)? onRead}) =>
    TsFilm.open(
      (start, end) async {
        onRead?.call(start, end);
        return Uint8List.sublistView(file, start, min(end, file.length));
      },
      file.length,
      languages: languages,
    );

typedef _Frame = ({int dts, int pts, bool key, int size});

/// The frames of a media segment.
List<_Frame> _frames(Uint8List s) {
  final d = ByteData.sublistView(s);
  // moof, mfhd (16), traf, tfhd (16), then tfdt and trun
  expect(String.fromCharCodes(s, 4, 8), 'moof');
  const tfdt = 8 + 16 + 8 + 16, trun = tfdt + 20;
  expect(String.fromCharCodes(s, tfdt + 4, tfdt + 8), 'tfdt');
  expect(String.fromCharCodes(s, trun + 4, trun + 8), 'trun');
  var dts = d.getUint32(tfdt + 12) * 0x100000000 + d.getUint32(tfdt + 16);
  final out = <_Frame>[];
  var bytes = 0;
  for (var i = 0; i < d.getUint32(trun + 12); i++) {
    final at = trun + 20 + 16 * i;
    out.add((
      dts: dts,
      pts: dts + d.getInt32(at + 12),
      key: d.getUint32(at + 8) & 0x10000 == 0,
      size: d.getUint32(at + 4),
    ));
    dts += d.getUint32(at);
    bytes += out.last.size;
  }
  expect(d.getUint32(trun + 16), d.getUint32(0) + 8, reason: 'the data starts after the mdat header');
  expect(d.getUint32(d.getUint32(0)), bytes + 8, reason: 'the mdat holds the frames');
  return out;
}

void main() {
  for (final (name, codec, languages) in [
    ('film_h265.ts', 'hev1.1.6.L', ['es', 'spa']), // open GOPs, two tracks of sound
    ('film_h264.ts', 'avc1.', const <String>[]), // a keyframe every 25 s; its clock starts over midway
  ]) {
    group(name, () {
      final file = _file(name);
      late TsFilm film;
      setUp(() async => film = await _open(file, languages: languages));

      test('its manifest: codecs, size, and segments that add up to its length', () {
        final mpd = film.manifest();
        expect(film.duration.inMilliseconds, closeTo(45100, 150));
        expect(mpd, allOf(contains('codecs="$codec'), contains('codecs="mp4a.40.2"')));
        expect(mpd, contains('width="64" height="48"'));
        final times = RegExp(r'<S (?:t="0" )?d="(\d+)"(?: r="(\d+)")?/>')
            .allMatches(mpd.split('</SegmentTimeline>')[0]);
        var count = 0, total = 0;
        for (final m in times) {
          final n = 1 + int.parse(m[2] ?? '0');
          count += n;
          total += n * int.parse(m[1]!);
        }
        expect(count, film.segments);
        expect(total, closeTo(film.duration.inMilliseconds, 1));
      });

      test('every frame once and in order, none after its segment is said to start', () async {
        final pictures = <_Frame>[], sounds = <_Frame>[];
        for (var n = 0; n < film.segments; n++) {
          final cut = await film.segment(n);
          final v = _frames(cut.video), a = _frames(cut.audio);
          expect(v.first.key, isTrue, reason: 'segment $n can be started at');
          final said = n == 0 ? 0 : (n + 1) * TsFilm.step;
          expect(v.first.pts / 90000, lessThanOrEqualTo(said + 0.3));
          expect(a.first.pts / 22050, lessThanOrEqualTo(said + 1));
          // One with no keyframe of its own goes again from the last one before
          pictures
            ..removeWhere((f) => f.dts >= v.first.dts)
            ..addAll(v);
          sounds.addAll(a);
        }
        expect(pictures, hasLength(450));
        for (var i = 1; i < pictures.length; i++) {
          expect(pictures[i].dts - pictures[i - 1].dts, 9000, reason: 'frame $i');
        }
        expect(pictures.map((f) => f.pts).toSet(), hasLength(450));
        expect(sounds.length, closeTo(45 * 22050 / 1024, 3));
        for (var i = 1; i < sounds.length; i++) {
          expect(sounds[i].dts - sounds[i - 1].dts, closeTo(1024, 3), reason: 'sound $i');
        }
      });

      test('a segment is the same on its own, with little read to find it', () async {
        for (var n = film.segments - 1; n >= 0; n--) {
          var read = 0;
          final alone = await _open(file, languages: languages, onRead: (start, end) => read += end - start);
          read = 0;
          final cut = await alone.segment(n), again = await film.segment(n);
          expect(cut.video, again.video, reason: 'segment $n');
          expect(cut.audio, again.audio, reason: 'segment $n');
          expect(read, lessThan(file.length));
        }
      });
    });
  }

  test('the sound asked for, else the first', () async {
    final file = _file('film_h265.ts', nulls: 0);
    final first = await _open(file), english = await _open(file, languages: ['eng', 'en']);
    final spanish = await _open(file, languages: ['es', 'spa']), other = await _open(file, languages: ['fra']);
    final wanted = (await spanish.segment(0)).audio;
    expect((await first.segment(0)).audio, (await english.segment(0)).audio);
    expect((await other.segment(0)).audio, (await english.segment(0)).audio);
    expect(wanted, isNot((await english.segment(0)).audio));
  });

  test('picture and sound of a segment come from one read; one that failed is read again', () async {
    final file = _file('film_h265.ts');
    var reads = 0, broken = false;
    final film = await _open(
      file,
      onRead: (_, _) {
        reads++;
        if (broken) throw const SocketException('gone');
      },
    );
    reads = 0;
    await Future.wait([film.segment(3), film.segment(3)]);
    final once = reads;
    await film.segment(3);
    expect(reads, once);
    final fresh = await _open(file, onRead: (_, _) => broken ? throw const SocketException('gone') : null);
    broken = true;
    await expectLater(fresh.segment(2), throwsA(isA<SocketException>()));
    broken = false;
    expect(_frames((await fresh.segment(2)).video), isNotEmpty);
  });

  test('what no receiver plays is told by its name', () async {
    await expectLater(
      _open(_file('film_mpeg2.ts', nulls: 0)),
      throwsA(isA<TsFilmException>().having((e) => e.codec, 'codec', 'MPEG-2')),
    );
    await expectLater(_open(Uint8List(100000)), throwsA(isA<TsFilmException>()));
  });
}
