import 'dart:typed_data';

/// One frame of a fragment: [duration] and [offset] (presentation less decoding) in the track's timescale.
typedef Mp4Sample = ({Uint8List data, int duration, int offset, bool key});

/// A track of a fragmented MP4: its [entry], the sample description box, says the codec.
class Mp4Track {
  const Mp4Track.video(this.timescale, this.entry, {required this.width, required this.height}) : video = true;
  const Mp4Track.audio(this.timescale, this.entry) : video = false, width = 0, height = 0;

  final int timescale, width, height;
  final Uint8List entry;
  final bool video;

  /// The initialization segment: the track alone, with no frames.
  Uint8List init() {
    const matrix = [0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x40000000];
    final empty = _u32s([0, 0]);
    return _join([
      box('ftyp', [
        'iso6'.codeUnits,
        _u32s([0]),
        'iso6dash'.codeUnits,
      ]),
      box('moov', [
        box('mvhd', [
          _u32s([0, 0, 0, 1000, 0, 0x10000]),
          _u16s([0x100, 0]),
          _u32s([0, 0, ...matrix, 0, 0, 0, 0, 0, 0, 2]),
        ]),
        box('trak', [
          box('tkhd', [
            _u32s([0x7, 0, 0, 1, 0, 0, 0, 0]),
            _u16s([0, 0, video ? 0 : 0x100, 0]),
            _u32s([...matrix, width << 16, height << 16]),
          ]),
          box('mdia', [
            box('mdhd', [
              _u32s([0, 0, 0, timescale, 0]),
              _u16s([0x55c4, 0]), // "und"
            ]),
            box('hdlr', [
              _u32s([0, 0]),
              (video ? 'vide' : 'soun').codeUnits,
              _u32s([0, 0, 0]),
              const [0],
            ]),
            box('minf', [
              video
                  ? box('vmhd', [
                      _u32s([1, 0, 0]),
                    ])
                  : box('smhd', [empty]),
              box('dinf', [
                box('dref', [
                  _u32s([0, 1]),
                  box('url ', [
                    _u32s([1]),
                  ]),
                ]),
              ]),
              box('stbl', [
                box('stsd', [
                  _u32s([0, 1]),
                  entry,
                ]),
                box('stts', [empty]),
                box('stsc', [empty]),
                box('stsz', [
                  _u32s([0, 0, 0]),
                ]),
                box('stco', [empty]),
              ]),
            ]),
          ]),
        ]),
        box('mvex', [
          box('trex', [
            _u32s([0, 1, 1, 0, 0, 0]),
          ]),
        ]),
      ]),
    ]);
  }

  /// A media segment: [samples] from [start] on, a decoding time in the timescale.
  static Uint8List fragment(int number, int start, List<Mp4Sample> samples) {
    // moof (8 + mfhd 16) + traf (8 + tfhd 16 + tfdt 20 + trun 20 + 16 a sample)
    final moof = 8 + 16 + 8 + 16 + 20 + 20 + 16 * samples.length;
    final run = Uint32List(4 * samples.length);
    var i = 0;
    for (final s in samples) {
      run[i++] = s.duration;
      run[i++] = s.data.length;
      run[i++] = s.key ? 0x02000000 : 0x01010000; // depends on no other, or does and is no sync sample
      run[i++] = s.offset & 0xffffffff;
    }
    return _join([
      box('moof', [
        box('mfhd', [
          _u32s([0, number]),
        ]),
        box('traf', [
          box('tfhd', [
            _u32s([0x020000, 1]),
          ]), // default-base-is-moof
          box('tfdt', [
            _u32s([0x01000000, start ~/ 0x100000000, start & 0xffffffff]),
          ]),
          box('trun', [
            _u32s([0x01000f01, samples.length, moof + 8]),
            _u32s(run),
          ]),
        ]),
      ]),
      box('mdat', [for (final s in samples) s.data]),
    ]);
  }
}

/// A visual sample entry [type] (avc1, hev1) with its [config] box.
Uint8List videoEntry(String type, int width, int height, Uint8List config) => box(type, [
  _u16s([0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, width, height]),
  _u32s([0x480000, 0x480000, 0]),
  _u16s([1]),
  Uint8List(32),
  _u16s([24, 0xffff]),
  config,
]);

/// An audio sample entry [type] (mp4a, ac-3) with its [config] box.
Uint8List audioEntry(String type, int channels, int rate, Uint8List config) => box(type, [
  _u16s([0, 0, 0, 1, 0, 0, 0, 0, channels, 16, 0, 0, rate, 0]),
  config,
]);

/// The esds box of AAC described by [config], its AudioSpecificConfig.
Uint8List aacConfig(List<int> config) => box('esds', [
  _u32s([0]),
  [0x03, 23 + config.length, 0, 0, 0],
  [0x04, 15 + config.length, 0x40, 0x15, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
  [0x05, config.length, ...config],
  const [0x06, 1, 2],
]);

Uint8List box(String type, List<List<int>> parts) {
  final length = parts.fold(8, (n, p) => n + p.length);
  final out = Uint8List(length);
  ByteData.sublistView(out).setUint32(0, length);
  out.setRange(4, 8, type.codeUnits);
  var at = 8;
  for (final p in parts) {
    out.setRange(at, at += p.length, p);
  }
  return out;
}

Uint8List _join(List<Uint8List> parts) {
  final out = BytesBuilder(copy: false);
  parts.forEach(out.add);
  return out.takeBytes();
}

Uint8List _u32s(List<int> values) {
  final out = ByteData(4 * values.length);
  for (var i = 0; i < values.length; i++) {
    out.setUint32(4 * i, values[i]);
  }
  return Uint8List.sublistView(out);
}

Uint8List _u16s(List<int> values) {
  final out = ByteData(2 * values.length);
  for (var i = 0; i < values.length; i++) {
    out.setUint16(2 * i, values[i]);
  }
  return Uint8List.sublistView(out);
}
