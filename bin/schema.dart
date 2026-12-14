library;

import 'dart:convert';
import 'dart:io';

import 'package:encore_repos/encore_repos.dart';
import 'package:http/http.dart' as http;

Future<void> main(List<String> args) async {
  if (args case [_, ...]) {
    stderr.writeln('Usage: dart run bin/schema.dart');
    exitCode = 64;
    return;
  }

  final schemaFile = File('schemas/mod.schema.json');
  final client = http.Client();
  try {
    final config = await Config.load(Directory.current);
    final beatmods = (await BeatModsIndex.fetch(client, knownGameVersions)).mods;
    final schema = switch (jsonDecode(await schemaFile.readAsString())) {
      Map<String, Object?> s => s,
      _ => throw BuildError('${schemaFile.path} is not a JSON object'),
    };

    final modProps = _at(schema, ['properties']);
    final releaseProps = _at(modProps, ['release', 'items', 'properties']);
    final dependencyKeys = _dependencyKeys(config.mods, beatmods);
    for (final props in [modProps, releaseProps]) {
      props['dependencies'] = {
        'description': _at(props, ['dependencies'])['description'],
        'type': 'object',
        'additionalProperties': false,
        'properties': dependencyKeys,
      };
    }
    modProps['identity'] = _identitySchema(_at(modProps, ['identity']), beatmods);

    await schemaFile.writeAsString('${const JsonEncoder.withIndent('  ').convert(schema)}\n');
    print('${schemaFile.path}: ${beatmods.length} BeatMods mods, ${config.mods.length} repository mods');
  } on BuildError catch (e) {
    stderr.writeln('error: $e');
    exitCode = 1;
  } finally {
    client.close();
  }
}

Map<String, Object?> _dependencyKeys(List<Mod> repoMods, List<BeatModsMod> beatmods) {
  final local = {for (final mod in repoMods) mod.id: mod};
  final keys = <String, Map<String, Object?>>{};

  for (final mod in beatmods) {
    final key = BeatModsIndex.keyFor(mod.name);
    final here = local.remove(key);
    keys[key] = _dependencyKey([('beatmods', _beatModsDoc(mod)), if (here != null) ('repo', _repoDoc(here))]);
  }
  for (final MapEntry(:key, value: mod) in local.entries) {
    keys[key] = _dependencyKey([('repo', _repoDoc(mod))]);
  }
  return Map.fromEntries(keys.entries.toList()..sort((a, b) => a.key.toLowerCase().compareTo(b.key.toLowerCase())));
}

Map<String, Object?> _dependencyKey(List<(String, String)> sources) => {
  'description': switch (sources) {
    [(_, final doc)] => doc,
    _ => sources.map((s) => '`"${s.$1}"`: ${s.$2}').join('\n\n---\n\n'),
  },
  'type': 'string',
  'enum': [for (final (source, _) in sources) source],
  'default': sources.first.$1,
  'x-taplo': {
    'docs': {
      'enumValues': [for (final (_, doc) in sources) doc],
    },
  },
};

Map<String, Object?> _identitySchema(Map<String, Object?> current, List<BeatModsMod> beatmods) => {
  'description': current['description'],
  'type': 'string',
  'enum': [for (final mod in beatmods) 'beatmods:${BeatModsIndex.keyFor(mod.name)}'],
  'x-taplo': {
    'docs': {
      'enumValues': [for (final mod in beatmods) _beatModsDoc(mod)],
    },
  },
};

String _beatModsDoc(BeatModsMod mod) {
  final missing = knownGameVersions.where((gv) => !mod.gameVersions.contains(gv)).toList()..sort();
  return [
    '**${mod.name}** (BeatMods #${mod.id})',
    if (mod.summary.isNotEmpty) mod.summary,
    'On BeatMods for: ${_versions(mod.gameVersions)}',
    if (missing.isNotEmpty) 'Not on BeatMods for ${missing.join(', ')}',
  ].join('\n\n');
}

String _repoDoc(Mod mod) => [
  '**${mod.name}** (this repository)',
  ?mod.summary,
  'Game versions here: ${_versions(mod.releases.expand((r) => r.gameVersions))}',
].join('\n\n');

String _versions(Iterable<String> versions) => switch (versions.toSet().toList()..sort()) {
  [] => 'every version',
  final list => list.join(', '),
};

Map<String, Object?> _at(Map<String, Object?> root, List<String> path) {
  var node = root;
  for (final key in path) {
    node = switch (node[key]) {
      Map<String, Object?> next => next,
      _ => throw BuildError('schema: missing ${path.join('.')}'),
    };
  }
  return node;
}
