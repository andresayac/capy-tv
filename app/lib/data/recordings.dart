import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../platform.dart';
import 'profiles.dart';

/// A channel recorded from the player: the stream as it came in (mpv's stream-record), not
/// converted, so recording costs next to nothing. One file per recording, named after the channel
/// and when it started.
class Recording {
  const Recording(this.file, this.title, this.at, this.bytes);

  final File file;
  final String title;
  final DateTime at;
  final int bytes;
}

abstract final class Recordings {
  /// Where tests keep theirs, away from the user's.
  @visibleForTesting
  static Directory? folderForTests;

  /// On Android the app's own folder on the device's storage (no permission needed; it goes with
  /// the app); on Windows Videos, as OneDrive often uploads Documents, a film of gigabytes and all;
  /// elsewhere Documents.
  static Future<Directory> folder() async {
    if (folderForTests case final dir?) return dir;
    if (isWindows) {
      if (_videos() case final videos?) return _inCapy(videos);
    }
    if (isAndroid) {
      final base = await getExternalStorageDirectory() ?? await getApplicationDocumentsDirectory();
      return Directory('${base.path}${pathSeparator}Recordings');
    }
    return _inCapy(await getApplicationDocumentsDirectory());
  }

  static Directory _inCapy(Directory base) =>
      Directory('${base.path}${pathSeparator}Capy TV${pathSeparator}Recordings');

  /// The user's Videos folder on Windows, when it is where it usually is. Only asked on Windows:
  /// dart:io's environment throws in a browser.
  static Directory? _videos() {
    final home = Platform.environment['USERPROFILE'];
    if (home == null || home.isEmpty) return null;
    final videos = Directory('$home\\Videos');
    return videos.existsSync() ? videos : null;
  }

  /// Where a version before Videos put them on Windows: still listed, so none is lost.
  static Future<Directory?> _before() async {
    if (folderForTests != null || !isWindows) return null;
    final old = _inCapy(await getApplicationDocumentsDirectory());
    return old.path == (await folder()).path ? null : old;
  }

  static String _two(int n) => n.toString().padLeft(2, '0');

  /// The names given in this run of the app, for files that may not be there yet: in lower case, as
  /// some devices take two that differ only in that for one.
  static final _given = <String>{};

  /// A new file for recording [title] now: MPEG-TS, which keeps any codec a channel sends and
  /// takes the jumps in a live stream's times. A title of nothing a file name may have is named
  /// [untitled], in the app's language. Never one that is there or was given before: two channels
  /// of one name (two playlists, a main one and a backup) may record the same programme together,
  /// the later one then named a second after.
  static Future<File> newFile(String title, {DateTime? now, String untitled = 'Channel', String? owner}) async {
    final dir = await folder()
      ..createSync(recursive: true);
    var t = now ?? DateTime.now();
    var safe = title.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F\x7F]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    // A guide that puts the synopsis in the title: names go to 255 bytes, and the date takes 23
    while (utf8.encode(safe).length > 200) {
      safe = safe.characters.skipLast(1).toString();
    }
    safe = safe.trim();
    File named() {
      final stamp = '${t.year}-${_two(t.month)}-${_two(t.day)} ${_two(t.hour)}.${_two(t.minute)}.${_two(t.second)}';
      return File('${dir.path}$pathSeparator${safe.isEmpty ? untitled : safe} $stamp.ts');
    }

    var file = named();
    while (file.existsSync() || !_given.add(file.path.toLowerCase())) {
      t = t.add(const Duration(seconds: 1));
      file = named();
    }
    if (owner != null) await _own(file, owner);
    return file;
  }

  /// Which profile made each recording, by file name; kept apart from the files, which any player
  /// may open. One not in it (made before this was kept) is every profile's.
  static const _ownersKey = 'recordings.owners';

  static Future<Map<String, String>> _owners() async {
    final raw = (await SharedPreferences.getInstance()).getString(_ownersKey);
    if (raw == null) return {};
    try {
      return (jsonDecode(raw) as Map).cast<String, String>();
    } on Object {
      return {};
    }
  }

  static Future<void> _own(File file, String profile) async {
    final owners = await _owners();
    owners[file.uri.pathSegments.last] = profile;
    await (await SharedPreferences.getInstance()).setString(_ownersKey, jsonEncode(owners));
  }

  /// Whether [profile] sees in Recordings what [owner] recorded or scheduled: its own, and what no
  /// profile is noted for. Kids have no Recordings, so what they record is there for every profile
  /// that is not a kids one. What a profile since deleted left is for the main one alone, as it may
  /// have been private; with the main one a kids profile, for all the others, or nobody would see
  /// it and it would only take room.
  static bool seenBy(String profile, String? owner) {
    if (owner == null || owner == profile) return true;
    final profiles = ProfileStore.instance.profiles;
    bool isKids(String id) => profiles.any((p) => p.id == id && p.kids);
    if (isKids(profile)) return false;
    if (profiles.any((p) => p.id == owner)) return isKids(owner);
    return profile == Profile.mainId || isKids(Profile.mainId);
  }

  static final _name = RegExp(r'^(.*) (\d{4})-(\d\d)-(\d\d) (\d\d)\.(\d\d)\.(\d\d)\.ts$');

  /// The recordings there are, the latest first: with [profile], those it sees (see [seenBy]).
  static Future<List<Recording>> list({String? profile}) async {
    final dirs = [await folder(), ?await _before()].where((d) => d.existsSync());
    final owners = profile == null ? const <String, String>{} : await _owners();
    final found = <Recording>[];
    for (final f in [for (final d in dirs) ...d.listSync().whereType<File>()]) {
      final name = f.path.split(pathSeparator).last;
      if (profile != null && !seenBy(profile, owners[name])) continue;
      final m = _name.firstMatch(name);
      final bytes = f.lengthSync();
      if (m == null || bytes == 0) continue;
      final at = DateTime(
        int.parse(m[2]!),
        int.parse(m[3]!),
        int.parse(m[4]!),
        int.parse(m[5]!),
        int.parse(m[6]!),
        int.parse(m[7]!),
      );
      found.add(Recording(f, m[1]!, at, bytes));
    }
    return found..sort((a, b) => b.at.compareTo(a.at));
  }
}
