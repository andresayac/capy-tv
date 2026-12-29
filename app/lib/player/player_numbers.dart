// A channel's number typed on the remote, as on any TV, and the way back to the channel before. A
// part of player_screen.dart: the screen mixes it in, and gives it what it names below.
part of 'player_screen.dart';

/// The channel of [channels] (the whole playlist's) with [number]. Providers combined in one list
/// each number theirs from 1: one of the [queue], which is what is being watched, goes first, and
/// one of [playing]'s provider before another's.
@visibleForTesting
LiveChannel? channelNumbered(int number, List<LiveChannel> channels, List<PlayItem> queue, PlayItem playing) {
  final found = [
    for (final c in channels)
      if (c.number == number) c,
  ];
  if (found.length < 2) return found.firstOrNull;
  final near = {for (final i in queue) i.ref?.id};
  final part = CombinedSource.partIn(playing.ref?.id ?? '');
  int rank(LiveChannel c) => (near.contains(c.id) ? 0 : 2) + (CombinedSource.partIn(c.id) == part ? 0 : 1);
  return found.reduce((a, b) => rank(b) < rank(a) ? b : a);
}

/// A channel and what is zapped through from it.
typedef _Place = ({List<PlayItem> items, int index});

mixin _PlayerNumbers on State<PlayerScreen> {
  // What it needs of the player screen
  PlayItem get _item;
  List<PlayItem> get _items;
  int get _index;
  bool get _stopped; // the sleep timer, or a day's time, closed the stream
  Future<void> _play(List<PlayItem> items, int index);
  void _poke();
  void _flashText(String text, {Duration time});

  /// How long after a digit the number is taken as whole.
  static const _numberWait = Duration(milliseconds: 1500);
  static const _numberDigits = 5;

  var _typed = ''; // the digits so far, shown over the picture
  Timer? _typedTimer;

  late _Place _watched = (items: widget.items, index: widget.index); // the channel last opened
  _Place? _before; // and the one before it

  static final _digits = {
    for (final (i, k) in const [
      LogicalKeyboardKey.digit0,
      LogicalKeyboardKey.digit1,
      LogicalKeyboardKey.digit2,
      LogicalKeyboardKey.digit3,
      LogicalKeyboardKey.digit4,
      LogicalKeyboardKey.digit5,
      LogicalKeyboardKey.digit6,
      LogicalKeyboardKey.digit7,
      LogicalKeyboardKey.digit8,
      LogicalKeyboardKey.digit9,
    ].indexed)
      k: i,
    for (final (i, k) in const [
      LogicalKeyboardKey.numpad0,
      LogicalKeyboardKey.numpad1,
      LogicalKeyboardKey.numpad2,
      LogicalKeyboardKey.numpad3,
      LogicalKeyboardKey.numpad4,
      LogicalKeyboardKey.numpad5,
      LogicalKeyboardKey.numpad6,
      LogicalKeyboardKey.numpad7,
      LogicalKeyboardKey.numpad8,
      LogicalKeyboardKey.numpad9,
    ].indexed)
      k: i,
  };

  void _typeDigit(int digit) {
    _typedTimer?.cancel();
    setState(() => _typed += '$digit');
    if (_typed.length >= _numberDigits) return _goToTyped();
    _typedTimer = Timer(_numberWait, () {
      if (!mounted) return;
      _stopped ? _clearTyped() : _goToTyped();
    });
  }

  void _clearTyped() {
    _typedTimer?.cancel();
    if (_typed.isNotEmpty) setState(() => _typed = '');
  }

  List<LiveChannel> get _numbered => currentCatalog.value?.loaded?.live ?? const [];

  LiveChannel? get _typedChannel => channelNumbered(int.parse(_typed), _numbered, _items, _item);

  /// To the channel typed; 0 alone is the one before, as on many remotes.
  void _goToTyped() {
    final number = int.parse(_typed), channel = _typedChannel;
    _clearTyped();
    if (number == 0) return _goBefore();
    final source = currentCatalog.value?.source;
    if (channel == null || source == null) {
      return _flashText(context.l10n.noChannelNumber(number), time: const Duration(seconds: 2));
    }
    if (channel.id == _item.ref?.id) return _poke();
    final at = _items.indexWhere((i) => i.isLive && i.ref?.id == channel.id);
    if (at >= 0) {
      unawaited(_play(_items, at));
      return;
    }
    // Not among those being zapped through: its category's from now on, as if opened from there
    final category = [
      for (final c in _numbered)
        if (c.categoryId == channel.categoryId) c,
    ];
    unawaited(
      _play([
        for (final c in category)
          PlayItem(url: source.liveUrl(c), title: c.name, ref: MediaRef.channel(c)).withHeaders(source.headersFor),
      ], category.indexOf(channel)),
    );
  }

  /// Back to the channel watched before this one, and with another press back to this.
  void _goBefore() {
    final before = _before;
    if (before == null) return _poke();
    unawaited(_play(before.items, before.index));
  }

  /// The channel zapped to is opened: the one it leaves is the one before. Not those only passed
  /// on the way.
  void _noteChannel() {
    final left = _watched;
    _watched = (items: _items, index: _index);
    if (left.items[left.index].ref?.id != _item.ref?.id) _before = left;
  }

  /// The number as it is typed, and the channel it is so far.
  Widget _typedNumber(BuildContext context) => Panel(
    radius: AppRadius.panel,
    color: AppColors.scrim,
    padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
    child: Semantics(
      liveRegion: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(
            _typed,
            style: const TextStyle(
              fontSize: 40,
              height: 1.1,
              fontWeight: FontWeight.w800,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          if (_typedChannel case final channel?)
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 320),
              child: Text(
                channel.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
        ],
      ),
    ),
  );
}
