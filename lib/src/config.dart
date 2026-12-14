import 'dart:io';

import 'package:tomly/tomly.dart' as toml;

final class BuildError implements Exception {
  BuildError(this.message);

  final String message;

  @override
  String toString() => message;
}

typedef Table = Map<String, Object?>;

final class RepositoryInfo {
  RepositoryInfo({
    required this.id,
    required this.name,
    required this.owner,
    this.contactUrl,
    this.infoUrl,
    this.rehost,
  });

  final String id;
  final String name;
  final String owner;
  final String? contactUrl;
  final String? infoUrl;

  final String? rehost;
}

sealed class ReleaseSource {}

final class DirectUrl extends ReleaseSource {
  DirectUrl(this.url);

  final String url;
}

final class GithubAsset extends ReleaseSource {
  GithubAsset({required this.repo, required this.tag, this.assetPattern});

  final String repo;
  final String tag;

  final String? assetPattern;
}

enum DependencySource { beatmods, repo }

final class Release {
  Release({
    required this.source,
    required this.version,
    required this.gameVersions,
    required this.platforms,
    required this.dependencies,
  });

  final ReleaseSource source;
  final String version;
  final List<String> gameVersions;
  final List<String>? platforms;

  final Map<String, DependencySource> dependencies;
}

final class Mod {
  Mod({
    required this.id,
    required this.name,
    required this.releases,
    this.author,
    this.summary,
    this.description,
    this.iconUrl,
    this.category,
    this.identity,
    this.github,
    this.sourceUrl,
    this.issuesUrl,
    this.plugin,
  });

  final String id;
  final String name;
  final String? author;
  final String? summary;
  final String? description;
  final String? iconUrl;
  final String? category;
  final String? identity;
  final String? github;
  final String? sourceUrl;
  final String? issuesUrl;

  final String? plugin;
  final List<Release> releases;

  String get pluginPath => 'Plugins/${plugin ?? '$id.dll'}';
}

final class Config {
  Config({required this.repository, required this.mods});

  static Future<Config> load(Directory root) async {
    final repository = File('${root.path}/repository.toml');
    final modsDir = Directory('${root.path}/mods');
    if (!await repository.exists()) throw BuildError('repository.toml not found in ${root.path}');
    if (!await modsDir.exists()) throw BuildError('mods/ not found in ${root.path}');
    return Config.parse(
      repository: await repository.readAsString(),
      mods: {
        await for (final file in modsDir.list())
          if (file is File && file.path.endsWith('.toml'))
            file.uri.pathSegments.last.replaceFirst(RegExp(r'\.toml$'), ''): await file.readAsString(),
      },
    );
  }

  factory Config.parse({required String repository, required Map<String, String> mods}) {
    final repo = _parseToml(repository, 'repository.toml');
    _checkKeys(repo, 'repository.toml', const {'id', 'name', 'owner', 'contactUrl', 'infoUrl', 'rehost'});

    final ids = mods.keys.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return Config(
      repository: RepositoryInfo(
        id: _req(repo, 'id', 'repository.toml'),
        name: _req(repo, 'name', 'repository.toml'),
        owner: _req(repo, 'owner', 'repository.toml'),
        contactUrl: _opt(repo, 'contactUrl', 'repository.toml'),
        infoUrl: _opt(repo, 'infoUrl', 'repository.toml'),
        rehost: _opt(repo, 'rehost', 'repository.toml'),
      ),
      mods: [for (final id in ids) _parseMod(id, _parseToml(mods[id]!, 'mods/$id.toml'))],
    );
  }

  final RepositoryInfo repository;
  final List<Mod> mods;
}

Table _parseToml(String source, String file) {
  try {
    return toml.parse(source);
  } on toml.TomlError catch (e) {
    throw BuildError('$file: $e');
  }
}

Mod _parseMod(String id, Table t) {
  final ctx = 'mods/$id.toml';
  if (t.containsKey('id')) throw BuildError('$ctx: remove `id`; the file name is the mod id');
  _checkKeys(t, ctx, const {
    'name', 'author', 'summary', 'description', 'iconUrl', 'category', 'identity', //
    'github', 'sourceUrl', 'issuesUrl', 'plugin', 'dependencies', 'platforms', 'release',
  });

  final github = _opt(t, 'github', ctx);
  final defaults = (
    dependencies: _dependencies(t, ctx) ?? const <String, DependencySource>{},
    platforms: _strings(t, 'platforms', ctx),
    github: github,
  );
  final releases = [
    for (final (i, r) in _tables(t, 'release', ctx).indexed) _parseRelease(r, '$ctx [[release]] #${i + 1}', defaults),
  ];
  if (releases.isEmpty) throw BuildError('$ctx: needs at least one [[release]]');

  return Mod(
    id: id,
    name: _req(t, 'name', ctx),
    author: _opt(t, 'author', ctx),
    summary: _opt(t, 'summary', ctx),
    description: _opt(t, 'description', ctx),
    iconUrl: _opt(t, 'iconUrl', ctx),
    category: _opt(t, 'category', ctx),
    identity: _opt(t, 'identity', ctx),
    github: github,
    sourceUrl: _opt(t, 'sourceUrl', ctx),
    issuesUrl: _opt(t, 'issuesUrl', ctx),
    plugin: _opt(t, 'plugin', ctx),
    releases: releases,
  );
}

Release _parseRelease(
  Table t,
  String ctx,
  ({Map<String, DependencySource> dependencies, List<String>? platforms, String? github}) defaults,
) {
  _checkKeys(t, ctx, const {'url', 'tag', 'asset', 'github', 'version', 'gameVersions', 'platforms', 'dependencies'});

  final source = switch (t) {
    {'url': String url, 'tag': _} => throw BuildError('$ctx: give either `url` or `tag`, not both ($url)'),
    {'url': String url} => DirectUrl(url),
    {'tag': String tag} => GithubAsset(
      repo: _opt(t, 'github', ctx) ?? defaults.github ?? (throw BuildError('$ctx: `tag` needs a `github` repo')),
      tag: tag,
      assetPattern: _opt(t, 'asset', ctx),
    ),
    _ => throw BuildError('$ctx: needs `url`, or `tag` with a `github` repo'),
  };

  final version = switch ((_opt(t, 'version', ctx), source)) {
    (final String v, _) => v,
    (null, GithubAsset(:final tag)) when tag.startsWith('v') => tag.substring(1),
    (null, GithubAsset(:final tag)) => tag,
    (null, DirectUrl()) => throw BuildError('$ctx: `version` is required with `url`'),
  };

  return Release(
    source: source,
    version: version,
    gameVersions: _strings(t, 'gameVersions', ctx) ?? const [],
    platforms: _strings(t, 'platforms', ctx) ?? defaults.platforms,
    dependencies: {...defaults.dependencies, ...?_dependencies(t, ctx)},
  );
}

// --------------------------------------------------------------------------
// Typed access to TOML tables.
// --------------------------------------------------------------------------

void _checkKeys(Table t, String ctx, Set<String> allowed) {
  final unknown = t.keys.where((k) => !allowed.contains(k)).toList();
  if (unknown.isNotEmpty) {
    throw BuildError('$ctx: unknown key(s) ${unknown.map((k) => '`$k`').join(', ')}');
  }
}

String? _opt(Table t, String key, String ctx) => switch (t[key]) {
  null => null,
  String s when s.trim().isEmpty => null,
  String s => s,
  final other => throw BuildError('$ctx: `$key` must be a string, got ${other.runtimeType}'),
};

String _req(Table t, String key, String ctx) => _opt(t, key, ctx) ?? (throw BuildError('$ctx: missing `$key`'));

List<String>? _strings(Table t, String key, String ctx) => switch (t[key]) {
  null => null,
  List<Object?> list when list.every((e) => e is String) => list.cast<String>(),
  _ => throw BuildError('$ctx: `$key` must be a list of strings'),
};

Map<String, DependencySource>? _dependencies(Table t, String ctx) => switch (t['dependencies']) {
  null => null,
  Table deps => {
    for (final MapEntry(:key, :value) in deps.entries)
      key: switch (value) {
        'beatmods' => .beatmods,
        'repo' => .repo,
        _ => throw BuildError('$ctx: dependencies.$key must be "beatmods" or "repo", got $value'),
      },
  },
  List<Object?> _ => throw BuildError(
    '$ctx: `dependencies` is a table now: write one `dependencies.<Name> = "beatmods"` (or "repo") line per dependency',
  ),
  final other => throw BuildError('$ctx: `dependencies` must be a table, got ${other.runtimeType}'),
};

List<Table> _tables(Table t, String key, String ctx) => switch (t[key]) {
  null => const [],
  List<Object?> list when list.every((e) => e is Table) => list.cast<Table>(),
  _ => throw BuildError('$ctx: `$key` must be an array of tables ([[$key]])'),
};
