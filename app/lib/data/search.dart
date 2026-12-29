import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'catalog.dart';
import 'epg.dart';
import 'matching.dart';
import 'models.dart';

/// What someone typed, matched the way people type: words in any order, without accents or
/// punctuation, a word cut short counts ("bre bad"), and a slip of one letter in a word of five
/// letters or more.
class SearchQuery {
  SearchQuery(String text) : this._(searchWords(text));

  SearchQuery._(this.words) : phrase = words.join(' ');

  final List<String> words;
  final String phrase;

  /// Whether it is made only of words that are tags elsewhere ("cast", on the way to "Cast Away"):
  /// it is looked for among all of a title's words ([titleWords]).
  late final bool tagsOnly = onlyTags(words);

  /// The year typed after a title: "dune 2021".
  late final int? _year = words.length > 1 ? releaseYear(words.last) : null;
  late final _withoutYear = SearchQuery._(words.sublist(0, words.length - 1));

  /// [score] for a movie or series that came out in [released], null when not known (read from the
  /// name for many, so only asked when it counts). A year typed after its title is that one, though
  /// its words do not have it: those of another year do not match.
  int? scoreDated(List<String> title, int? Function() released) {
    final s = score(title);
    if (s != null || _year == null) return s;
    final year = released();
    if (year != null && year != _year) return null;
    final undated = _withoutYear.score(title);
    return undated == null || year == null ? undated : undated + 30;
  }

  /// Too short to look for: fewer than two letters in all.
  bool get isEmpty => phrase.replaceAll(' ', '').length < 2;

  /// How well a title with these [title] words matches: null when it does not, higher when it
  /// matches better. The whole title, then its start, then every word whole, then the rest.
  int? score(List<String> title) {
    if (words.isEmpty) return null;
    var total = 0, matched = 0;
    for (final q in words) {
      var best = 0;
      for (final t in title) {
        final s = switch (t) {
          _ when t == q => 30,
          _ when t.startsWith(q) => 20,
          _ when q.length >= 3 && t.contains(q) => 8,
          _ when q.length >= 5 && t.length >= 4 && _nearly(q, t) => 6,
          _ => 0,
        };
        if (s > best) best = s;
      }
      // Written as one word what the title splits: "spiderman" for "Spider-Man", "xmen"
      if (best == 0 && q.length >= 4) {
        for (var i = 0; i < title.length - 1 && best == 0; i++) {
          if (title.sublist(i).join().startsWith(q)) best = 20;
        }
      }
      // A number written the other way: "rocky 2" for "Rocky II"
      if (best == 0 && title.contains(_sameNumber[q])) best = 30;
      if (best == 0) {
        if (_optional.contains(q)) continue; // an article the title does not carry: "the matrix"
        return null; // every other word must be there
      }
      matched++;
      total += best;
    }
    if (matched == 0) return null;
    final joined = title.join(' ');
    if (joined == phrase) {
      total += 200;
    } else if (joined.startsWith(phrase)) {
      total += 80;
    } else if (joined.contains(phrase)) {
      total += 30;
    }
    return total - (title.length - words.length).clamp(0, 20); // fewer other words, closer
  }

  /// Whether every word searched is a word of [title] or its start ("ana" is not in "mañana"): the
  /// guide's programme names are short and many, and a match inside a word would bring half of them.
  bool wholeWords(List<String> title) => words.every((q) => _optional.contains(q) || title.any((t) => t.startsWith(q)));

  /// Articles a search may carry and a title may not.
  static const _optional = {
    'the',
    'a',
    'an',
    'el',
    'la',
    'los',
    'las',
    'un',
    'una',
    'le',
    'les',
    'der',
    'die',
    'das',
    'il',
  };

  /// Numbers 2 to 10 in Roman numerals and digits, each to the other.
  static final _sameNumber = {
    for (final (i, r) in ['ii', 'iii', 'iv', 'v', 'vi', 'vii', 'viii', 'ix', 'x'].indexed) ...{
      r: '${i + 2}',
      '${i + 2}': r,
    },
  };

  /// One letter changed, added or missing; or [q] so typed at the start of a longer [t].
  static bool _nearly(String q, String t) {
    bool oneEdit(String a, String b) {
      if ((a.length - b.length).abs() > 1) return false;
      var i = 0, j = 0, edits = 0;
      while (i < a.length && j < b.length) {
        if (a[i] == b[j]) {
          i++;
          j++;
          continue;
        }
        if (++edits > 1) return false;
        if (a.length > b.length) {
          i++;
        } else if (b.length > a.length) {
          j++;
        } else {
          i++;
          j++;
        }
      }
      return edits + (a.length - i) + (b.length - j) <= 1;
    }

    if (oneEdit(q, t)) return true;
    // A word cut short with a slip in it: "spidr" for "spiderman"
    return q.length >= 5 && t.length > q.length && oneEdit(q, t.substring(0, min(t.length, q.length)));
  }
}

/// A playlist's catalog made searchable: every title's words, worked out once off the UI thread.
class SearchIndex {
  SearchIndex._(this.data, this._movies, this._series, this._live);

  final CatalogData data;
  final _Words _movies, _series, _live;

  static final _built = Expando<Future<SearchIndex>>();

  /// The index of [data], built the first time it is asked for.
  static Future<SearchIndex> of(CatalogData data) => _built[data] ??= () async {
    final words = await compute(_wordsOf, [
      [for (final m in data.movies) m.name],
      [for (final s in data.series) s.name],
      [for (final c in data.live) c.name],
    ]);
    return SearchIndex._(data, words[0], words[1], words[2]);
  }();

  static List<_Words> _wordsOf(List<List<String>> names) {
    // One copy of each word and of each title's words: titles repeat, a version per language or
    // quality, and their words much more
    final words = <String, String>{}, titles = <String, List<String>>{};
    List<String> kept(List<String> found) {
      if (found.isEmpty) return const [];
      return titles[found.join(' ')] ??= List.generate(
        found.length,
        (i) => words[found[i]] ??= found[i],
        growable: false,
      );
    }

    _Words wordsOf(List<String> names) {
      final tagged = <int, List<String>>{};
      final all = List.generate(names.length, (i) {
        final whole = titleWords(names[i]), words = withoutTags(whole);
        if (words.length < whole.length) tagged[i] = kept(whole);
        return kept(words);
      }, growable: false);
      return _Words(all, tagged);
    }

    return [for (final list in names) wordsOf(list)];
  }

  /// What matches [q], best first; at equal match, the most recent and best rated. Movies and
  /// series the provider lists more than once, a version per language or quality, come as one:
  /// the same words and year.
  SearchResults search(SearchQuery q) {
    List<List<T>> ranked<T>(List<T> items, _Words words, int? Function(T) year, double? Function(T) rating) {
      // At equal match, by year and rating: worked out once per hit, not in each comparison
      num tieBreak(T x) => (year(x) ?? 0) * 10 + (rating(x) ?? 0);
      final hits = <(T, int, String, num)>[];
      for (var i = 0; i < items.length; i++) {
        final x = items[i];
        if (words.score(i, q, (w) => q.scoreDated(w, () => year(x))) case final s?) {
          hits.add((x, s, data.keyOf(x as Object), tieBreak(x)));
        }
      }
      hits.sort((a, b) => a.$2 != b.$2 ? b.$2.compareTo(a.$2) : b.$4.compareTo(a.$4));
      final groups = <String, List<T>>{}; // in the order of their best version
      for (final (x, _, key, _) in hits) {
        (groups[key] ??= []).add(x);
      }
      return groups.values.toList();
    }

    return SearchResults(
      movies: ranked(data.movies, _movies, (m) => m.year ?? yearInTitle(m.name), (m) => m.rating),
      series: ranked(data.series, _series, (s) => s.year ?? yearInTitle(s.name), (s) => s.rating),
      channels: _channels(q),
    );
  }

  /// The channels that match [q], best first; at equal match by their number ("ESPN 1" before
  /// "ESPN 29"), and those with none by name.
  List<LiveChannel> _channels(SearchQuery q) {
    final hits = <(LiveChannel, int)>[];
    for (var i = 0; i < data.live.length; i++) {
      if (_live.score(i, q, q.score) case final s?) hits.add((data.live[i], s));
    }
    hits.sort((a, b) {
      if (a.$2 != b.$2) return b.$2.compareTo(a.$2);
      final an = a.$1.number, bn = b.$1.number;
      if (an != null && bn != null && an != bn) return an.compareTo(bn);
      if ((an == null) != (bn == null)) return an == null ? 1 : -1;
      return a.$1.name.compareTo(b.$1.name);
    });
    return [for (final (c, _) in hits) c];
  }
}

/// The words of each title of a list, as search compares them.
class _Words {
  const _Words(this._words, this._tagged);

  final List<List<String>> _words;

  /// All the words of the titles that have a tag among them, by their place in the list.
  final Map<int, List<String>> _tagged;

  /// The [score] of title [i] for [q]. A search made only of tags looks at a title's tags too, after
  /// what matches without them: "cast" finds "Cast Away", and before it "Casting".
  int? score(int i, SearchQuery q, int? Function(List<String> title) score) {
    final s = score(_words[i]);
    if (s != null || !q.tagsOnly) return s;
    final whole = _tagged[i];
    final t = whole == null ? null : score(whole);
    return t == null ? null : t - 25;
  }
}

class SearchResults {
  const SearchResults({required this.movies, required this.series, required this.channels});

  final List<List<Movie>> movies; // each title with its versions, the best match first
  final List<List<Series>> series;
  final List<LiveChannel> channels;

  bool get isEmpty => movies.isEmpty && series.isEmpty && channels.isEmpty;
}

/// A programme of the guide that matches a search, with the channel that shows it.
typedef OnAir = ({LiveChannel channel, EpgEntry programme});

/// Programmes on [channels] whose title matches [q], on now or starting within [ahead]: what is
/// on now first, then by start; then, for a channel with none of those, the latest it aired and
/// still keeps (catch-up), the latest first. One per channel.
List<OnAir> searchGuide(
  EpgGuide guide,
  List<LiveChannel> channels,
  SearchQuery q, {
  DateTime? now,
  Duration ahead = const Duration(hours: 12),
}) {
  final t = now ?? DateTime.now(), until = t.add(ahead);
  final found = <OnAir>[];
  final titles = <String, bool>{}; // the same programme name comes up on many days and channels
  for (final c in channels) {
    EpgEntry? aired; // the latest that matched and is kept
    var coming = false;
    // By start, so it stops at the first programme too late, with no list of the window made
    for (final e in guide.forChannel(c.epgId)) {
      if (!e.start.isBefore(until)) break;
      final ended = !e.end.isAfter(t);
      if (ended && !c.keeps(e.end, t)) continue;
      final hit = titles.putIfAbsent(e.title, () {
        final w = q.tagsOnly ? titleWords(e.title) : searchWords(e.title);
        return q.score(w) != null && q.wholeWords(w);
      });
      if (!hit) continue;
      if (ended) {
        aired = e;
        continue;
      }
      found.add((channel: c, programme: e));
      coming = true;
      break;
    }
    if (!coming && aired != null) found.add((channel: c, programme: aired));
  }
  // On now, then coming, then aired; the aired latest first
  int rank(EpgEntry e) => e.isNow(t) ? 0 : (e.end.isAfter(t) ? 1 : 2);
  found.sort((a, b) {
    final ra = rank(a.programme), rb = rank(b.programme);
    if (ra != rb) return ra - rb;
    return ra == 2 ? b.programme.start.compareTo(a.programme.start) : a.programme.start.compareTo(b.programme.start);
  });
  return found;
}

/// The last searches of a profile, newest first, kept on the device.
class RecentSearches {
  RecentSearches._();

  static const max = 8;
  static String _key(String profileId) => 'search.recent.$profileId';

  static Future<List<String>> of(String profileId) async =>
      (await SharedPreferences.getInstance()).getStringList(_key(profileId)) ?? const [];

  /// Notes [text] as searched, on top; the same search typed differently counts once.
  static Future<void> add(String profileId, String text) async {
    final t = text.trim();
    if (SearchQuery(t).isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final list = [
      t,
      for (final s in prefs.getStringList(_key(profileId)) ?? const <String>[])
        if (looseTitle(s, anyScript: true) != looseTitle(t, anyScript: true)) s,
    ].take(max).toList();
    await prefs.setStringList(_key(profileId), list);
  }

  static Future<void> clear(String profileId) async => (await SharedPreferences.getInstance()).remove(_key(profileId));
}
