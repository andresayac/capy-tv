import 'dart:typed_data';

import 'fmp4.dart';

/// What a track of a TS file is in an MP4: its [codec] string, as a manifest names it, and [track].
typedef TsTrackInfo = ({String codec, Mp4Track track});

/// The NAL units of an access unit in Annex B form (each after a 00 00 01), with no copy made.
List<Uint8List> nalUnits(Uint8List b) {
  final out = <Uint8List>[];
  var start = -1, i = 0;
  void end(int at) {
    if (start < 0) return;
    while (at > start && b[at - 1] == 0) {
      at--; // the zeros before the next start code
    }
    if (at > start) out.add(Uint8List.sublistView(b, start, at));
  }

  while (i + 2 < b.length) {
    final c = b[i + 2];
    if (c > 1) {
      i += 3;
    } else if (c == 1 && b[i] == 0 && b[i + 1] == 0) {
      end(i);
      start = i += 3;
    } else {
      i++;
    }
  }
  end(b.length);
  return out;
}

/// [units] as MP4 carries them, each after its length.
Uint8List withLengths(Iterable<Uint8List> units) {
  final out = Uint8List(units.fold(0, (n, u) => n + 4 + u.length));
  final view = ByteData.sublistView(out);
  var at = 0;
  for (final u in units) {
    view.setUint32(at, u.length);
    out.setRange(at + 4, at += 4 + u.length, u);
  }
  return out;
}

/// H.264 or H.265 as TS carries it.
enum TsVideo {
  h264,
  h265;

  int typeOf(Uint8List unit) => this == h264 ? unit[0] & 0x1f : unit[0] >> 1 & 0x3f;

  /// Delimiters and filler, which MP4 has no use for.
  bool drops(int type) => this == h264 ? type == 9 || type == 12 : type == 35 || type == 38;

  /// Whether decoding can start at an access unit of these [units]; [marked]: the file says so.
  bool startsAt(List<Uint8List> units, {required bool marked}) {
    final types = {for (final u in units) typeOf(u)};
    if (this == h265) return types.any((t) => t >= 16 && t <= 21);
    if (types.contains(5)) return true;
    // An open GOP starts at no IDR but at a picture with the parameter sets, which many files do not
    // mark: known by what the stream says of it, or by all of it being I slices
    return types.contains(7) && (marked || units.any(_recovers) || _allIntra(units));
  }

  /// The track, from an access unit's [units]; null when it lacks the parameter sets.
  TsTrackInfo? describe(List<Uint8List> units, int timescale) {
    List<Uint8List> of(int type) => [
      for (final u in units)
        if (typeOf(u) == type) u,
    ];
    return this == h264 ? _h264(of(7), of(8), timescale) : _h265(of(32), of(33), of(34), timescale);
  }
}

/// Whether [u] is an H.264 SEI unit with a recovery point message: decoding can start there.
bool _recovers(Uint8List u) {
  if (u[0] & 0x1f != 6) return false;
  final r = _Bits(u, 1);
  int number() {
    var n = 0, byte = r.bits(8);
    for (; byte == 0xff; byte = r.bits(8)) {
      n += byte;
    }
    return n + byte;
  }

  while (r.left > 2) {
    final type = number(), size = number();
    if (type == 6) return true;
    if (size > r.left) return false;
    r.bits(8 * size);
  }
  return false;
}

/// Whether the H.264 picture in [units] has only I slices.
bool _allIntra(List<Uint8List> units) {
  final slices = units.where((u) => u[0] & 0x1f == 1);
  return slices.isNotEmpty &&
      slices.every((u) {
        final r = _Bits(u, 1)..ue(); // past its first macroblock
        return r.ue() % 5 == 2;
      });
}

List<int> _sized(Uint8List u) => [u.length >> 8, u.length & 0xff, ...u];

TsTrackInfo? _h264(List<Uint8List> sps, List<Uint8List> pps, int timescale) {
  if (sps.isEmpty || pps.isEmpty) return null;
  final s = sps.first, r = _Bits(s, 1);
  final profile = r.bits(8);
  r
    ..bits(16)
    ..ue();
  var chroma = 1, luma = 8, chromaDepth = 8;
  final high = const {100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135}.contains(profile);
  if (high) {
    chroma = r.ue();
    if (chroma == 3) r.bits(1);
    luma = 8 + r.ue();
    chromaDepth = 8 + r.ue();
    r.bits(1);
    if (r.bits(1) == 1) {
      for (var i = 0; i < (chroma == 3 ? 12 : 8); i++) {
        if (r.bits(1) == 0) continue;
        var last = 8, next = 8;
        for (var j = 0; j < (i < 6 ? 16 : 64); j++) {
          if (next != 0) next = (last + r.se()) & 0xff;
          if (next != 0) last = next;
        }
      }
    }
  }
  r.ue();
  final order = r.ue();
  if (order == 0) {
    r.ue();
  } else if (order == 1) {
    r
      ..bits(1)
      ..se()
      ..se();
    for (var n = r.ue(); n > 0; n--) {
      r.se();
    }
  }
  r
    ..ue()
    ..bits(1);
  var width = 16 * (r.ue() + 1), height = 16 * (r.ue() + 1);
  final frames = r.bits(1);
  height *= 2 - frames;
  if (frames == 0) r.bits(1);
  r.bits(1);
  if (r.bits(1) == 1) {
    width -= (r.ue() + r.ue()) * (chroma == 1 || chroma == 2 ? 2 : 1);
    height -= (r.ue() + r.ue()) * (chroma == 1 ? 2 : 1) * (2 - frames);
  }
  final config = box('avcC', [
    [1, s[1], s[2], s[3], 0xff, 0xe0 | 1],
    _sized(s),
    [pps.length],
    for (final p in pps) _sized(p),
    if (high) [0xfc | chroma, 0xf8 | luma - 8, 0xf8 | chromaDepth - 8, 0],
  ]);
  return (
    codec: 'avc1.${[for (final b in s.sublist(1, 4)) b.toRadixString(16).padLeft(2, '0')].join()}',
    track: Mp4Track.video(timescale, videoEntry('avc1', width, height, config), width: width, height: height),
  );
}

TsTrackInfo? _h265(List<Uint8List> vps, List<Uint8List> sps, List<Uint8List> pps, int timescale) {
  if (vps.isEmpty || sps.isEmpty || pps.isEmpty) return null;
  final r = _Bits(sps.first, 2);
  r.bits(4);
  final layers = r.bits(3), nested = r.bits(1);
  final general = [for (var i = 0; i < 12; i++) r.bits(8)]; // profile, compatibility, constraints, level
  if (layers > 0) {
    final has = [for (var i = 0; i < layers; i++) (profile: r.bits(1), level: r.bits(1))];
    r.bits(2 * (8 - layers));
    for (final h in has) {
      if (h.profile == 1) r.bits(88);
      if (h.level == 1) r.bits(8);
    }
  }
  r.ue();
  final chroma = r.ue();
  if (chroma == 3) r.bits(1);
  var width = r.ue(), height = r.ue();
  if (r.bits(1) == 1) {
    width -= (r.ue() + r.ue()) * (chroma == 1 || chroma == 2 ? 2 : 1);
    height -= (r.ue() + r.ue()) * (chroma == 1 ? 2 : 1);
  }
  final luma = r.ue(), chromaDepth = r.ue();
  final config = box('hvcC', [
    [1, ...general, 0xf0, 0, 0xfc, 0xfc | chroma, 0xf8 | luma, 0xf8 | chromaDepth, 0, 0],
    [layers + 1 << 3 | nested << 2 | 3, 3],
    for (final (type, units) in [(32, vps), (33, sps), (34, pps)]) ...[
      [type, units.length >> 8, units.length & 0xff],
      for (final u in units) _sized(u),
    ],
  ]);
  var compatibility = 0; // its bits the other way round, as the string has them
  for (var i = 0; i < 32; i++) {
    if (general[1 + i ~/ 8] >> (7 - i % 8) & 1 == 1) compatibility |= 1 << i;
  }
  final constraints = general.sublist(5, 11);
  while (constraints.isNotEmpty && constraints.last == 0) {
    constraints.removeLast();
  }
  String hex(int v) => v.toRadixString(16).toUpperCase();
  return (
    codec: [
      'hev1',
      '${const ['', 'A', 'B', 'C'][general[0] >> 6]}${general[0] & 0x1f}',
      hex(compatibility),
      '${general[0] & 0x20 == 0 ? 'L' : 'H'}${general[11]}',
      ...constraints.map(hex),
    ].join('.'),
    track: Mp4Track.video(timescale, videoEntry('hev1', width, height, config), width: width, height: height),
  );
}

/// AAC in ADTS or AC-3, as TS carries them.
enum TsAudio {
  aac(1024, 7),
  ac3(1536, 7);

  const TsAudio(this.samples, this.headLength);

  /// In each frame, and the bytes that say its length.
  final int samples, headLength;

  /// The length of the frame at [i] of [b], or 0 when none starts there.
  int frameAt(Uint8List b, int i) {
    if (this == aac) {
      if (b[i] != 0xff || b[i + 1] & 0xf6 != 0xf0) return 0;
      final length = (b[i + 3] & 0x3) << 11 | b[i + 4] << 3 | b[i + 5] >> 5;
      return length > _adtsHead(b[i + 1]) && b[i + 2] >> 2 & 0xf < _aacRates.length ? length : 0;
    }
    if (b[i] != 0x0b || b[i + 1] != 0x77 || b[i + 5] >> 3 > 10) return 0;
    final code = b[i + 4] & 0x3f, rate = b[i + 4] >> 6;
    if (code >= 38 || rate == 3) return 0;
    final kbps = _ac3Rates[code >> 1];
    return switch (rate) {
      0 => kbps * 4,
      1 => 2 * (kbps * 1000 * 1536 ~/ (44100 * 16) + (code & 1)),
      _ => kbps * 6,
    };
  }

  /// The bytes of [frame] an MP4 keeps: AAC goes without its ADTS header.
  Uint8List strip(Uint8List frame) => this == aac ? Uint8List.sublistView(frame, _adtsHead(frame[1])) : frame;

  /// The track, from its first [frame]; its timescale is its sample rate.
  TsTrackInfo describe(Uint8List frame) {
    if (this == aac) {
      final object = (frame[2] >> 6) + 1, index = frame[2] >> 2 & 0xf;
      final channels = (frame[2] & 1) << 2 | frame[3] >> 6, rate = _aacRates[index];
      final config = aacConfig([object << 3 | index >> 1, (index & 1) << 7 | channels << 3]);
      final count = channels == 0 ? 2 : (channels == 7 ? 8 : channels);
      return (
        codec: 'mp4a.40.$object',
        track: Mp4Track.audio(rate, audioEntry('mp4a', count, _entryRate(rate), config)),
      );
    }
    final rate = const [48000, 44100, 32000][frame[4] >> 6];
    final r = _Bits(frame, 5);
    final stream = r.bits(5), mode = r.bits(3), layout = r.bits(3);
    if (layout & 1 == 1 && layout != 1) r.bits(2);
    if (layout & 4 != 0) r.bits(2);
    if (layout == 2) r.bits(2);
    final low = r.bits(1);
    final v =
        (frame[4] >> 6) << 22 | stream << 17 | mode << 14 | layout << 11 | low << 10 | (frame[4] & 0x3f) >> 1 << 5;
    final config = box('dac3', [
      [v >> 16, v >> 8 & 0xff, v & 0xff],
    ]);
    final count = const [2, 1, 2, 3, 3, 4, 4, 5][layout] + low;
    return (codec: 'ac-3', track: Mp4Track.audio(rate, audioEntry('ac-3', count, rate, config)));
  }

  static int _adtsHead(int second) => second & 1 == 1 ? 7 : 9; // with a CRC, two more
  static int _entryRate(int rate) => rate > 0xffff ? 0 : rate; // 16 bits hold no more
}

const _aacRates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350];
const _ac3Rates = [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 448, 512, 576, 640];

/// The bits of a parameter set from byte [at] on, its emulation prevention bytes skipped. Past the
/// end it reads zeros.
class _Bits {
  _Bits(this._b, int at) : _byte = at;

  final Uint8List _b;
  int _byte;
  var _bit = 0, _zeros = 0;

  /// The bytes not begun yet.
  int get left => _b.length - _byte;

  int bits(int n) {
    var v = 0;
    for (; n > 0; n--) {
      v = v << 1 | _next();
    }
    return v;
  }

  int _next() {
    if (_byte >= _b.length) return 0;
    if (_bit == 0 && _zeros >= 2 && _b[_byte] == 3) {
      _byte++;
      _zeros = 0;
      if (_byte >= _b.length) return 0;
    }
    final v = _b[_byte] >> (7 - _bit) & 1;
    if (++_bit == 8) {
      _zeros = _b[_byte] == 0 ? _zeros + 1 : 0;
      _bit = 0;
      _byte++;
    }
    return v;
  }

  int ue() {
    var zeros = 0;
    while (zeros < 32 && _next() == 0) {
      zeros++;
    }
    return zeros == 32 ? 0 : (1 << zeros) - 1 + bits(zeros);
  }

  int se() {
    final v = ue();
    return v.isOdd ? (v + 1) >> 1 : -(v >> 1);
  }
}
