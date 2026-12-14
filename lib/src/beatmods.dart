import 'dart:convert';

import 'package:http/http.dart' as http;

import 'config.dart';

typedef BeatModsMod = ({int id, String name, String summary, Set<String> gameVersions});

final class BeatModsIndex {
  BeatModsIndex(Iterable<BeatModsMod> mods)
    : mods = mods.toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase())) {
    for (final mod in this.mods) {
      _byKey[keyFor(mod.name).toLowerCase()] = mod;
      _byId[mod.id] = mod;
    }
  }
  static String keyFor(String name) => name.replaceAll('+', 'Plus').replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');

  final List<BeatModsMod> mods;
  final _byKey = <String, BeatModsMod>{};
  final _byId = <int, BeatModsMod>{};

  static Future<BeatModsIndex> fetch(http.Client client, Iterable<String> gameVersions) async {
    final byId = <int, BeatModsMod>{};
    for (final gv in gameVersions) {
      final url = Uri.https('beatmods.com', '/api/mods', {
        'gameName': 'BeatSaber',
        'gameVersion': gv,
        'status': 'verified',
        'platform': 'universalpc',
      });
      final res = await client.get(url, headers: {'User-Agent': 'encore-repo-builder'});
      final entries = switch ((res.statusCode, res.statusCode == 200 ? jsonDecode(res.body) : null)) {
        (200, {'mods': List<Object?> mods}) => mods,
        (final code, _) => throw BuildError('GET $url failed: HTTP $code'),
      };
      for (final entry in entries) {
        if (entry case {'mod': {'id': int id, 'name': String name}}) {
          final summary = switch (entry) {
            {'mod': {'summary': String s}} => s.trim(),
            _ => '',
          };
          byId[id] = (id: id, name: name, summary: summary, gameVersions: {...?byId[id]?.gameVersions, gv});
        }
      }
    }
    return BeatModsIndex(byId.values);
  }

  BeatModsMod? lookup(String ref) => switch (int.tryParse(ref)) {
    final id? => _byId[id],
    null => _byKey[keyFor(ref).toLowerCase()],
  };

  List<String> similar(String ref) {
    final wanted = keyFor(ref).toLowerCase();
    return [
      for (final mod in mods)
        if (keyFor(mod.name).toLowerCase() case final key when key.contains(wanted) || wanted.contains(key))
          keyFor(mod.name),
    ];
  }
}
