import 'catalog.dart';
import 'library.dart';
import 'matching.dart';
import 'models.dart';
import 'source.dart';

/// A series a profile follows with episodes after the last one it watched.
typedef NewEpisodes = ({Series series, Episode next, int count});

/// The series a profile has been watching whose provider added episodes since: those the listing
/// says changed after the profile's last episode ([Series.updated]), then their episodes after
/// that one. Only a few series are asked about at a time, each once a session (again if it failed),
/// so nothing is asked of the provider for series that did not change.
class NewEpisodeFinder {
  NewEpisodeFinder(this.source);

  final ContentSource source;
  final _details = <String, Future<SeriesDetail?>>{};

  /// With [upNext], instead: the series whose last episode watched was seen to the end, whatever
  /// the provider changed, for the next one waiting ("Up next").
  Future<List<NewEpisodes>> find(Library library, CatalogData data, {int max = 8, bool upNext = false}) async {
    final series = {for (final s in data.series) s.id: s};
    // The latest episode watched of each series, newest first
    // By title: two copies of a series (4K, another provider) are one, at the latest episode in either
    final last = <String, HistoryEntry>{}, real = <String, HistoryEntry>{}; // real: specials aside
    for (final h in library.history) {
      if (h.ref.kind != MediaKind.episode || h.ref.seriesId == null) continue;
      // For what comes next, one only opened (the next episode starting by itself, left within
      // seconds) is passed over: the one seen to the end before it still says what is next
      if (upNext && !h.resumable && h.progress < 0.95) continue;
      final key = seriesKey(h.ref), had = last[key];
      if ((h.ref.season ?? 0) > 0) real.putIfAbsent(key, () => h);
      // For what is new, a special seen since does not say how far it got: the last real episode does
      if (had == null || (!upNext && had.ref.season == 0 && !had.resumable && (h.ref.season ?? 0) > 0)) last[key] = h;
    }
    final changed = [
      for (final h in last.values)
        // Still in the middle of the last one: that is "Continue watching", not news
        if (series[h.ref.seriesId] case final s?
            when !h.resumable &&
                (upNext
                    ? h.progress >= 0.95 && !(s.updated?.isAfter(h.updated) ?? false)
                    : s.updated != null && s.updated!.isAfter(h.updated)))
          (s, h),
    ].take(max);
    final found = <NewEpisodes>[];
    for (final (s, h) in changed) {
      final d = await (_details[s.id] ??= source
          .seriesDetail(s)
          .then<SeriesDetail?>(
            (d) => d,
            onError: (_) {
              // ignore: unawaited_futures, the map's entry taken out, not a call
              _details.remove(s.id); // asked again the next time Home is built
              return null;
            },
          ));
      if (d == null) continue;
      List<Episode> following(MediaRef r) => [
        for (final e in [for (final list in d.seasons.values) ...list])
          // After a special (season 0, listed last) come the other specials, not the whole series again
          if (e.season == r.season ? e.number > (r.number ?? 0) : r.season != 0 && e.season > (r.season ?? 0)) e,
      ];
      var after = following(h.ref);
      // The last special seen halfway through the series: it goes on where it was left
      if (after.isEmpty && h.ref.season == 0) {
        if (real[seriesKey(h.ref)] case final r? when !r.resumable) after = following(r.ref);
      }
      if (after.isEmpty) continue;
      found.add((series: s, next: after.first, count: after.length));
    }
    return found;
  }
}
