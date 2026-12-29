import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'fmp4.dart';
import 'ts_codecs.dart';

/// Gives the bytes of a file from [start] up to [end], fewer only at its end.
typedef TsRead = Future<Uint8List> Function(int start, int end);

/// Why a TS film cannot be served: what it holds that no receiver plays ([codec]), or null when the
/// file itself makes no sense.
class TsFilmException implements Exception {
  const TsFilmException(this.message, {this.codec});

  final String message;
  final String? codec;

  @override
  String toString() => 'TsFilmException: $message';
}

/// A film in an MPEG-TS file as DASH, which a Cast receiver plays: it takes no such file, and no
/// H.265 in TS at all. Its frames go into fragmented MP4 as they are, nothing is encoded again, and
/// only the parts asked for are read.
///
/// The file has no index, so where a segment starts is not known until it is looked for, by the
/// times in the file. Segment n goes from the first keyframe decoded at n × [step] or later to
/// where the next one starts; the manifest gives every segment a step more than that, so what it
/// says a segment has is never before the segment's own start. The receiver goes by the times in
/// the segments, which are the file's from its first one on.
class TsFilm {
  TsFilm._(this._read, this._size);

  static const _packet = 188;
  static const _block = 1504 * _packet; // what is read, and kept, at once
  static const _clock = 90000;
  static const _headLimit = 32, _tailLimit = 32, _scanLimit = 256; // blocks
  static const _maxRun = 24;
  static const _maxBack = 3; // segments

  /// What opening a film reads first, from its start.
  static const firstRead = _block;

  /// Seconds of film in a segment; longer than a film's keyframes are usually apart.
  static const step = 10;

  final TsRead _read;
  final int _size;
  final _blocks = <int, Uint8List>{}; // the last ones read, oldest first
  final _starts = <int, int>{0: 0}; // where the segments known so far start
  final _keyless = <int>{}; // of those, the ones at no keyframe
  final _cut = <int, Future<({Uint8List video, Uint8List audio})>>{}; // the last ones cut, oldest first
  Future<void> _last = Future.value(); // what is being cut: one at a time, the provider allows few connections

  late final int _videoPid, _audioPid, _zero;
  late final TsVideo _video;
  late final TsAudio _audio;
  late final TsTrackInfo _videoInfo, _audioInfo;
  late final int _end; // on the 90 kHz clock, from [_zero]

  /// Opens the file [read] gives, of [size] bytes. Of its audio tracks the first in one of
  /// [languages] is served (the tags files mark them with, the ones wanted first), else its first.
  static Future<TsFilm> open(TsRead read, int size, {List<String> languages = const []}) async {
    final film = TsFilm._(read, size);
    await film._open(languages);
    return film;
  }

  Duration get duration => Duration(milliseconds: _end * 1000 ~/ _clock);

  /// The segments: the last one takes what is left, a step or two, so that none starts past the end.
  int get segments => max(1, (_end / (step * _clock)).ceil() - 1);

  Uint8List get videoInit => _videoInfo.track.init();
  Uint8List get audioInit => _audioInfo.track.init();

  /// The DASH manifest, its segments at v/n.m4s and a/n.m4s beside it, and v/init.mp4 and a/init.mp4.
  String manifest() {
    final n = segments, total = _end / _clock;
    final ms = (_end * 1000 / _clock).round();
    final times = n == 1
        ? '<S t="0" d="$ms"/>'
        : '<S t="0" d="${2000 * step}"/>'
              '${n > 2 ? '<S d="${1000 * step}"${n > 3 ? ' r="${n - 3}"' : ''}/>' : ''}'
              '<S d="${ms - 1000 * step * n}"/>';
    String set(String kind, String name, String codec, int bandwidth, String more) =>
        '<AdaptationSet contentType="$kind" mimeType="$kind/mp4" segmentAlignment="true" startWithSAP="1">'
        '<SegmentTemplate timescale="1000" startNumber="0" initialization="$name/init.mp4" media="$name/\$Number\$.m4s">'
        '<SegmentTimeline>$times</SegmentTimeline></SegmentTemplate>'
        '<Representation id="$name" codecs="$codec" bandwidth="$bandwidth" $more/></AdaptationSet>';
    final v = _videoInfo.track;
    return '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" profiles="urn:mpeg:dash:profile:isoff-live:2011" '
        'mediaPresentationDuration="PT${total.toStringAsFixed(3)}S" minBufferTime="PT4S"><Period id="0" start="PT0S">'
        '${set('video', 'v', _videoInfo.codec, _size * 8 ~/ max(1, total), 'width="${v.width}" height="${v.height}"')}'
        '${set('audio', 'a', _audioInfo.codec, 192000, 'audioSamplingRate="${_audioInfo.track.timescale}"')}'
        '</Period></MPD>\n';
  }

  /// Segment [n], its picture and its sound apart. Both come from the same bytes, and the receiver
  /// asks for them one after the other: the last few are kept.
  Future<({Uint8List video, Uint8List audio})> segment(int n) {
    RangeError.checkValueInInterval(n, 0, segments - 1);
    if (_cut.remove(n) case final kept?) return _cut[n] = kept;
    final made = _last.then((_) => _segment(n));
    _last = made.then((_) {}, onError: (Object _) {});
    _cut[n] = made;
    if (_cut.length > 3) _cut.remove(_cut.keys.first);
    made.catchError((Object _) {
      if (identical(_cut[n], made)) _cut.remove(n); // asked again, tried again
      return (video: Uint8List(0), audio: Uint8List(0));
    }).ignore();
    return made;
  }

  Future<void> _open(List<String> languages) async {
    final tables = _Tables();
    final first = await _blockAt(0);
    if (first.length < 2 * _packet || first[0] != 0x47 || first[_packet] != 0x47) {
      throw const TsFilmException('No transport stream');
    }
    // The tables may come after some of the streams: read first, and then the streams from the start
    for (var b = 0; tables.streams == null; b++) {
      if (b >= _headLimit || b * _block >= _size) throw const TsFilmException('No program in it');
      final bytes = await _blockAt(b);
      for (var i = 0; i + _packet <= bytes.length && tables.streams == null; i += _packet) {
        tables.add(bytes, i);
      }
    }
    final streams = tables.streams!;
    final video = streams.where((s) => s.video != null).firstOrNull;
    if (video == null) {
      final other = streams.where((s) => const {0x01, 0x02, 0x10, 0xea}.contains(s.type)).firstOrNull;
      throw TsFilmException('No picture a receiver plays', codec: other == null ? null : _names[other.type]);
    }
    final sounds = streams.where((s) => s.audio != null).toList();
    if (sounds.isEmpty) {
      final other = streams.where((s) => _names.containsKey(s.type) && s != video).firstOrNull;
      throw TsFilmException('No sound a receiver plays', codec: other == null ? null : _names[other.type]);
    }
    final audio = [for (final l in languages) ...sounds.where((s) => s.language == l)].firstOrNull ?? sounds.first;
    _videoPid = video.pid;
    _video = video.video!;
    _audioPid = audio.pid;
    _audio = audio.audio!;

    TsTrackInfo? picture, sound;
    int? firstVideo, firstAudio;
    final units = _Units(_videoPid, _audioPid, 0);
    for (var b = 0; picture == null || sound == null; b++) {
      if (b >= _headLimit || b * _block >= _size) throw const TsFilmException('Its streams do not start');
      units.add(await _blockAt(b));
      if ((b + 1) * _block >= _size) units.end();
      for (final u in units.take()) {
        if (u.video) {
          firstVideo ??= u.dts;
          picture ??= _video.describe(nalUnits(u.data), _clock);
        } else {
          firstAudio ??= u.pts;
          if (sound == null) {
            final at = _frame(u.data, 0);
            if (at != null) sound = _audio.describe(Uint8List.sublistView(u.data, at.at, at.at + at.length));
          }
        }
      }
    }
    _videoInfo = picture;
    _audioInfo = sound;
    final apart = _signed(firstAudio! - firstVideo!);
    // Sound that starts long before or after its picture is no reason to move the film
    _zero = apart < 0 && apart > -_clock ? firstAudio : firstVideo;

    int? last;
    for (var tail = 4; last == null; tail *= 2) {
      if (tail > _tailLimit) throw const TsFilmException('No times at its end');
      final whole = (_size - 1) ~/ _block + 1, from = max(0, whole - tail);
      await _fetch(from, whole);
      for (var b = from; b < whole; b++) {
        for (final t in _times(await _blockAt(b))) {
          final at = _signed(t.pts - _zero);
          if (last == null || at > last) last = at;
        }
      }
      if (from == 0) break;
    }
    // Pieces joined with times of their own, or cut short, would put the segments anywhere
    final bytesPerSecond = last == null || last <= 0 ? 0 : _size / (last / _clock);
    if (last == null || bytesPerSecond < 4000 || bytesPerSecond > 40000000) {
      throw const TsFilmException('Its times make no sense');
    }
    _end = last + _clock ~/ 25; // the last frame's own time
  }

  /// [t] on a clock that starts over every 26 hours: as less than half of that away.
  static int _signed(int t) => ((t + (1 << 32)) & 0x1ffffffff) - (1 << 32);

  int _at(int t) => _signed(t - _zero);

  /// Whether segment [n] starts at the access unit decoded at [dts]: at a keyframe, or, when none
  /// comes for a whole step, just before the next segment may start.
  static bool _begins(int n, int dts, bool Function() key) =>
      dts >= ((n + 1) * step - 1) * _clock || dts >= n * step * _clock && key();

  bool _isKey(_Unit u) => _video.startsAt(nalUnits(u.data), marked: u.marked);

  Future<({Uint8List video, Uint8List audio})> _segment(int n) async {
    final start = await _start(n), last = n == segments - 1;
    // With no keyframe of its own its picture goes again from the last one before: a receiver that
    // jumps here could show nothing of it otherwise. Not from further back than a few segments: a
    // film with no keyframe known as such would be read from its start for each of them
    var from = start;
    for (var m = n; _keyless.contains(m); m--) {
      if (n - m == _maxBack) {
        from = start;
        break;
      }
      from = await _start(m - 1);
    }
    final units = _Units(_videoPid, _audioPid, from);
    final pictures = <({int dts, int pts, bool key, Uint8List data})>[];
    final sounds = <_Unit>[];
    int? end, endTime;
    final perStep = (_size / (_end / _clock) * step / _block).ceil();
    // The whole of it in one request, or nearly, and what is missing in small ones
    var run = min(_maxRun, perStep + perStep ~/ 8 + 1);
    var b = from ~/ _block, ready = b;
    for (var done = false; !done; b++) {
      if (b * _block >= _size) break;
      if (b - from ~/ _block > _scanLimit + 4 * perStep) throw const TsFilmException('A segment with no end');
      if (b >= ready) {
        await _fetch(b, ready = b + run);
        run = max(1, min(_maxRun, perStep ~/ 6));
      } else {
        await Future<void>.delayed(Duration.zero); // the screen goes on between blocks
      }
      final bytes = await _blockAt(b);
      units.add(b == from ~/ _block ? Uint8List.sublistView(bytes, from % _block) : bytes);
      if ((b + 1) * _block >= _size) units.end();
      for (final u in units.take()) {
        if (!u.video) {
          if (u.offset >= start) sounds.add(u);
          continue;
        }
        if (end != null) continue;
        final dts = _at(u.dts), nals = nalUnits(u.data);
        final types = [for (final x in nals) _video.typeOf(x)];
        final key = _video.startsAt(nals, marked: u.marked);
        if (!last && u.offset > start && _begins(n + 1, dts, () => key)) {
          if (!key) _keyless.add(n + 1);
          end = u.offset;
          endTime = dts;
          continue;
        }
        final kept = [
          for (final (i, x) in nals.indexed)
            if (!_video.drops(types[i])) x,
        ];
        if (kept.isNotEmpty) pictures.add((dts: dts, pts: _at(u.pts), key: key, data: withLengths(kept)));
      }
      done = end != null && !units.audioPendingBefore(end);
    }
    if (end != null) _starts[n + 1] = end;

    final frames = <Mp4Sample>[];
    for (final (i, p) in pictures.indexed) {
      final next = i + 1 < pictures.length ? pictures[i + 1].dts : endTime;
      final length = next == null ? 0 : next - p.dts;
      // A frame as long as the one before, where the times go back or there is no next
      final usual = frames.isEmpty ? _clock ~/ 25 : frames.last.duration;
      frames.add((data: p.data, duration: length > 0 ? length : usual, offset: p.pts - p.dts, key: p.key));
    }
    return (
      video: Mp4Track.fragment(n + 1, max(0, pictures.firstOrNull?.dts ?? n * step * _clock), frames),
      audio: _sound(n, [
        for (final u in sounds)
          if (end == null || u.offset < end) u,
      ]),
    );
  }

  /// The sound of segment [n]: the frames that begin in [units].
  Uint8List _sound(int n, List<_Unit> units) {
    final rate = _audioInfo.track.timescale;
    final frames = <({int at, Uint8List data})>[];
    var rest = Uint8List(0);
    int? next;
    for (final u in units) {
      final data = rest.isEmpty
          ? u.data
          : (BytesBuilder(copy: false)
                  ..add(rest)
                  ..add(u.data))
                .takeBytes();
      // The time of a unit is that of the first frame that begins in it, not of one it ends
      final own = rest.length, time = (_at(u.pts) * rate / _clock).round();
      var i = 0, timed = false;
      while (true) {
        final f = _frame(data, i);
        if (f == null) break;
        if (f.at >= own && !timed) {
          timed = true;
          // Rounded times jitter by a sample or two; what is more is a gap, or a jump
          if (next == null || (time - next).abs() > rate ~/ 100) next = time;
        }
        next ??= time;
        if (next >= 0) {
          frames.add((at: next, data: _audio.strip(Uint8List.sublistView(data, f.at, f.at + f.length))));
        }
        next += _audio.samples;
        i = f.at + f.length;
      }
      rest = Uint8List.sublistView(data, i);
      if (rest.length > 0x2000) rest = Uint8List(0); // no frames in it
    }
    return Mp4Track.fragment(n + 1, frames.firstOrNull?.at ?? n * step * rate, [
      for (final (i, f) in frames.indexed)
        (
          data: f.data,
          duration: i + 1 < frames.length && frames[i + 1].at > f.at ? frames[i + 1].at - f.at : _audio.samples,
          offset: 0,
          key: true,
        ),
    ]);
  }

  /// The first whole audio frame in [b] from [from] on, and that what follows it is one too, when
  /// there is enough of it to tell.
  ({int at, int length})? _frame(Uint8List b, int from) {
    for (var i = from; i + _audio.headLength <= b.length; i++) {
      final length = _audio.frameAt(b, i);
      if (length == 0) continue;
      final next = i + length;
      if (next > b.length) {
        if (i == from) return null; // the next unit goes on with it
        continue;
      }
      if (i != from && next + _audio.headLength <= b.length && _audio.frameAt(b, next) == 0) continue;
      return (at: i, length: length);
    }
    return null;
  }

  /// Where segment [n] starts. Not the one after the last one cut, it is looked for: nearer each
  /// time by the times found, and then unit by unit.
  Future<int> _start(int n) async {
    if (_starts[n] case final known?) return known;
    final wanted = n * step * _clock;
    var (low, lowTime, high, highTime) = (0, 0, (_size - 1) ~/ _block + 1, _end);
    for (final MapEntry(:key, :value) in _starts.entries) {
      // Known ones are at their time or up to a step after it
      if (key < n && value ~/ _block > low) (low, lowTime) = (value ~/ _block, key * step * _clock);
      if (key > n && value ~/ _block < high) (high, highTime) = (value ~/ _block + 1, (key + 1) * step * _clock);
    }
    for (var i = 0; i < 24 && high - low > 1 && wanted - lowTime > 2 * _clock; i++) {
      final share = (wanted - _clock - lowTime) / max(1, highTime - lowTime);
      final guess = i.isOdd && i > 4 ? (low + high) ~/ 2 : low + ((high - low) * share).floor();
      final at = guess.clamp(low + 1, high - 1);
      int? time;
      for (var b = at; b < high && time == null; b++) {
        time = _times(await _blockAt(b)).where((t) => t.video).map((t) => _at(t.dts)).firstOrNull;
      }
      if (time != null && time < wanted) {
        (low, lowTime) = (at, time);
      } else {
        (high, highTime) = (at, time ?? highTime);
      }
    }
    final units = _Units(_videoPid, _audioPid, low * _block);
    for (var b = low; b * _block < _size && b - low < _scanLimit; b++) {
      units.add(await _blockAt(b));
      if ((b + 1) * _block >= _size) units.end();
      for (final u in units.take()) {
        if (!u.video || !_begins(n, _at(u.dts), () => _isKey(u))) continue;
        if (!_isKey(u)) _keyless.add(n);
        return _starts[n] = u.offset;
      }
    }
    throw const TsFilmException('No start for a segment');
  }

  /// The times of the units that start in [bytes], a block.
  Iterable<({bool video, int pts, int dts})> _times(Uint8List bytes) sync* {
    for (var i = 0; i + _packet <= bytes.length; i += _packet) {
      final pid = (bytes[i + 1] & 0x1f) << 8 | bytes[i + 2];
      if (bytes[i] != 0x47 || bytes[i + 1] & 0x40 == 0 || pid != _videoPid && pid != _audioPid) continue;
      final head = _PesHead.read(bytes, _payload(bytes, i), i + _packet);
      if (head?.pts case final pts?) yield (video: pid == _videoPid, pts: pts, dts: head!.dts ?? pts);
    }
  }

  Future<Uint8List> _blockAt(int b) async {
    if (_blocks[b] == null) await _fetch(b, b + 1);
    return _blocks[b]!;
  }

  /// Has blocks [from] up to [to] at hand, in one request for those that are not.
  Future<void> _fetch(int from, int to) async {
    to = min(to, (_size - 1) ~/ _block + 1);
    while (from < to && _blocks.containsKey(from)) {
      _blocks[from] = _blocks.remove(from)!; // used again
      from++;
    }
    if (from >= to) return;
    final start = from * _block, end = min(_size, to * _block);
    final bytes = await _read(start, end);
    if (bytes.length != end - start) throw const TsFilmException('The file came short');
    for (var b = from; b < to; b++) {
      _blocks.remove(b);
      // A copy: a block kept would otherwise keep the whole answer
      _blocks[b] = bytes.sublist((b - from) * _block, min(bytes.length, (b - from + 1) * _block));
    }
    while (_blocks.length > max(_maxRun, _tailLimit) + 8) {
      _blocks.remove(_blocks.keys.first);
    }
  }
}

/// Streams no receiver plays, by their type.
const _names = {
  0x01: 'MPEG-1',
  0x02: 'MPEG-2',
  0x10: 'MPEG-4',
  0xea: 'VC-1',
  0x03: 'MP2',
  0x04: 'MP2',
  0x11: 'AAC LATM',
  0x87: 'E-AC-3',
  0x82: 'DTS',
  0x85: 'DTS',
  0x8a: 'DTS',
};

/// Where the payload of the packet at [i] starts; its end when it has none.
int _payload(Uint8List b, int i) {
  final control = b[i + 3] >> 4 & 0x3;
  if (control & 1 == 0) return i + 188;
  return control & 2 == 0 ? i + 4 : min(i + 188, i + 5 + b[i + 4]);
}

/// The start of a PES packet: its times, where its [data] starts, and how many bytes of it follow
/// (0: until the next one).
class _PesHead {
  const _PesHead(this.pts, this.dts, this.data, this.length);

  final int? pts, dts;
  final int data, length;

  static _PesHead? read(Uint8List b, int p, int end) {
    if (p + 9 > end || b[p] != 0 || b[p + 1] != 0 || b[p + 2] != 1) return null;
    final flags = b[p + 7] >> 6, head = b[p + 8], length = b[p + 4] << 8 | b[p + 5];
    final data = p + 9 + head;
    if (data > end) return null;
    int time(int i) => (b[i] >> 1 & 7) << 30 | b[i + 1] << 22 | b[i + 2] >> 1 << 15 | b[i + 3] << 7 | b[i + 4] >> 1;
    return _PesHead(
      flags >= 2 && head >= 5 ? time(p + 9) : null,
      flags == 3 && head >= 10 ? time(p + 14) : null,
      data,
      length == 0 ? 0 : max(0, length - 3 - head),
    );
  }
}

/// A frame of video, or a run of audio, whole: the packet it starts in is at [offset] in the file.
class _Unit {
  _Unit(this.offset, this.pts, this.dts, this.length, {required this.video, required this.marked});

  final int offset, pts, dts, length;
  final bool video, marked; // [marked]: decoding may start here, the packet says
  final _parts = BytesBuilder(copy: false);
  late final Uint8List data = _parts.takeBytes();
}

/// Puts together the units of two streams from the packets of a file, from [_at] on.
class _Units {
  _Units(this._videoPid, this._audioPid, this._at);

  final int _videoPid, _audioPid;
  int _at;
  _Unit? _video, _audio; // being put together
  final _done = <_Unit>[];
  var _held = Uint8List(0); // a packet cut by the end of what came

  List<_Unit> take() {
    final done = [..._done];
    _done.clear();
    return done;
  }

  /// Whether sound that started before [offset] still comes.
  bool audioPendingBefore(int offset) => (_audio?.offset ?? offset) < offset;

  void add(Uint8List b) {
    if (_held.isNotEmpty) {
      final whole = BytesBuilder(copy: false)
        ..add(_held)
        ..add(b);
      b = whole.takeBytes();
    }
    var i = 0;
    while (i + 188 <= b.length) {
      if (b[i] != 0x47) {
        i++; // bytes lost or added: on from the next packet
        _at++;
        continue;
      }
      _packet(b, i);
      i += 188;
      _at += 188;
    }
    _held = b.sublist(i);
  }

  void end() {
    if (_video case final u?) _done.add(u);
    if (_audio case final u?) _done.add(u);
    _video = _audio = null;
  }

  void _packet(Uint8List b, int i) {
    final pid = (b[i + 1] & 0x1f) << 8 | b[i + 2], video = pid == _videoPid;
    if (!video && pid != _audioPid || b[i + 1] & 0x80 != 0) return;
    var p = _payload(b, i);
    final end = i + 188;
    var unit = video ? _video : _audio;
    if (b[i + 1] & 0x40 != 0) {
      final head = _PesHead.read(b, p, end);
      if (head == null) return;
      p = head.data;
      // One with no time goes on with the one before
      if (head.pts case final pts?) {
        if (unit != null) _done.add(unit);
        final marked = b[i + 3] & 0x20 != 0 && b[i + 4] > 0 && b[i + 5] & 0x40 != 0;
        unit = _Unit(_at, pts, head.dts ?? pts, head.length, video: video, marked: marked);
        video ? _video = unit : _audio = unit;
      }
    }
    if (unit == null || p >= end) return;
    unit._parts.add(Uint8List.sublistView(b, p, end));
    if (!video && unit.length > 0 && unit._parts.length >= unit.length) {
      _done.add(unit);
      _audio = null;
    }
  }
}

typedef _Stream = ({int pid, int type, TsVideo? video, TsAudio? audio, String? language});

/// Reads the streams of the first program from the PAT and its PMT.
class _Tables {
  List<_Stream>? streams;
  int? _pmt;
  final _partial = <int, List<int>>{};

  void add(Uint8List b, int i) {
    final pid = (b[i + 1] & 0x1f) << 8 | b[i + 2];
    if (b[i] != 0x47 || pid != 0 && pid != _pmt) return;
    var p = _payload(b, i);
    final end = i + 188;
    if (p >= end) return;
    if (b[i + 1] & 0x40 != 0) {
      p += 1 + b[p];
      if (p >= end) return;
      _partial[pid] = [];
    }
    final section = _partial[pid];
    if (section == null) return;
    section.addAll(b.getRange(p, end));
    if (section.length < 3) return;
    final length = 3 + ((section[1] & 0xf) << 8 | section[2]);
    if (section.length < length) return;
    _partial.remove(pid);
    if (length < 16) return;
    if (pid == 0 && section[0] == 0) {
      for (var j = 8; j + 4 <= length - 4; j += 4) {
        if (section[j] << 8 | section[j + 1] case final program when program != 0) {
          _pmt ??= (section[j + 2] & 0x1f) << 8 | section[j + 3];
        }
      }
    } else if (pid == _pmt && section[0] == 2) {
      streams = _streams(section, length - 4);
    }
  }

  static List<_Stream> _streams(List<int> s, int end) {
    final out = <_Stream>[];
    var i = 12 + ((s[10] & 0xf) << 8 | s[11]);
    while (i + 5 <= end) {
      final type = s[i], pid = (s[i + 1] & 0x1f) << 8 | s[i + 2];
      final next = min(end, i + 5 + ((s[i + 3] & 0xf) << 8 | s[i + 4]));
      String? language;
      var ac3 = type == 0x81;
      for (var d = i + 5; d + 2 <= next; d += 2 + s[d + 1]) {
        if (s[d] == 0x0a && d + 5 <= next) language = String.fromCharCodes(s, d + 2, d + 5).toLowerCase();
        if (s[d] == 0x6a && type == 0x06) ac3 = true;
      }
      out.add((
        pid: pid,
        type: type,
        video: switch (type) {
          0x1b => TsVideo.h264,
          0x24 => TsVideo.h265,
          _ => null,
        },
        audio: type == 0x0f ? TsAudio.aac : (ac3 ? TsAudio.ac3 : null),
        language: language,
      ));
      i = next;
    }
    return out;
  }
}
