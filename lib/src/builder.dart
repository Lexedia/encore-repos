import 'dart:typed_data';

import 'beatmods.dart';
import 'cache.dart';
import 'config.dart';
import 'github.dart';
import 'zip.dart';

const knownGameVersions = {'1.40.8', '1.44.1'};
const pcPlatforms = {'steampc', 'oculuspc', 'universalpc'};

typedef BuildResult = ({Map<String, Object?> listing, Map<String, ArchiveRecord> cache, List<String> warnings});

final class Builder {
  Builder({
    required this.config,
    required this.github,
    required this.beatmods,
    required this.cache,
    this.publish = false,
    void Function(String)? log,
  }) : _log = log ?? ((_) {});

  final Config config;
  final GitHub github;
  final BeatModsIndex beatmods;

  final Map<String, ArchiveRecord> cache;

  final bool publish;
  final void Function(String) _log;

  final _usedCache = <String, ArchiveRecord>{};

  late final _resolved = {for (final MapEntry(:key, :value) in cache.entries) ?value.resolvedFrom: key};
  final _warnings = <String>[];

  Future<BuildResult> build() async {
    final repo = config.repository;
    final ids = <String>{};
    final packages = <Map<String, Object?>>[];

    for (final mod in config.mods) {
      if (!ids.add(mod.id)) throw BuildError('duplicate mod id "${mod.id}"');
      packages.add(await _package(mod));
    }

    for (final pkg in packages) {
      for (final version in pkg['versions'] as List<Map<String, Object?>>) {
        for (final dep in version['dependencies'] as List<String>) {
          if (!dep.contains(':') && !ids.contains(dep)) {
            throw BuildError(
              '${pkg['id']} ${version['version']}: dependencies.$dep = "repo", but there is no mods/$dep.toml '
              '(use "beatmods" for BeatMods mods)',
            );
          }
        }
      }
    }

    packages.sort((a, b) => (a['name'] as String).toLowerCase().compareTo((b['name'] as String).toLowerCase()));
    final listing = <String, Object?>{
      'schemaVersion': 1,
      'id': repo.id,
      'name': repo.name,
      'owner': repo.owner,
      'contactUrl': ?repo.contactUrl,
      'infoUrl': ?repo.infoUrl,
      'packages': packages,
    };
    return (listing: listing, cache: _usedCache, warnings: _warnings);
  }

  Future<Map<String, Object?>> _package(Mod mod) async {
    final versions = <Map<String, Object?>>[];
    for (final release in mod.releases) {
      versions.add(await _version(mod, release));
    }
    return {
      'id': mod.id,
      'identity': ?mod.identity.let((identity) => _identity(identity, mod.id)),
      'name': mod.name,
      'summary': ?mod.summary,
      'description': ?mod.description,
      'iconUrl': ?mod.iconUrl,
      'category': ?mod.category,
      'author': ?mod.author,
      'sourceUrl': ?(mod.sourceUrl ?? mod.github.let((g) => 'https://github.com/$g')),
      'issuesUrl': ?(mod.issuesUrl ?? mod.github.let((g) => 'https://github.com/$g/issues')),
      'versions': versions,
    };
  }

  Future<Map<String, Object?>> _version(Mod mod, Release release) async {
    final label = '${mod.id} ${release.version}';
    final lookup = switch (release.source) {
      GithubAsset(:final repo, :final tag, :final assetPattern) => '$repo@$tag/${assetPattern ?? ''}',
      DirectUrl() => null,
    };
    final sourceUrl = switch ((release.source, _resolved[lookup])) {
      (DirectUrl(:final url), _) => url,
      (GithubAsset(), final String cached) => cached,
      (GithubAsset(:final repo, :final tag, :final assetPattern), null) => await github.resolveAsset(
        repo,
        tag,
        assetPattern,
      ),
    };
    if (!sourceUrl.startsWith('https://')) throw BuildError('$label: download URL must be https: $sourceUrl');

    final record = (await _record(mod, release, sourceUrl, label)).copyWith(resolvedFrom: lookup);
    _usedCache[sourceUrl] = record;

    if (record.ignored.isNotEmpty) {
      _warnings.add('$label: not installed by Encore (outside Plugins/ and Libs/): ${record.ignored.join(', ')}');
    }
    switch (release.gameVersions) {
      case []:
        _warnings.add('$label: no gameVersions, so it matches EVERY game version');
      case final gvs:
        for (final gv in gvs.where((gv) => !knownGameVersions.contains(gv))) {
          _warnings.add('$label: game version $gv is not one of ${knownGameVersions.join(', ')}');
        }
    }
    if (release.platforms case final p? when !pcPlatforms.containsAll(p)) {
      throw BuildError('$label: unknown platforms $p (expected some of ${pcPlatforms.join(', ')})');
    }

    return {
      'version': release.version,
      'gameVersions': release.gameVersions,
      'platforms': ?release.platforms,
      'downloadUrl': record.downloadUrl,
      'fileSizeBytes': record.size,
      'hash': {'algorithm': 'sha256', 'value': record.sha256},
      'dependencies': [
        for (final MapEntry(key: name, value: source) in release.dependencies.entries)
          _dependency(name, source, release.gameVersions, label),
      ],
      'files': [
        for (final f in record.files)
          {
            'path': f.path,
            'hash': {'algorithm': 'sha256', 'value': f.sha256},
          },
      ],
    };
  }

  String _dependency(String name, DependencySource source, List<String> gameVersions, String label) {
    switch (source) {
      case .repo:
        return name;
      case .beatmods:
        final mod = _beatMods(name, '$label: dependencies.$name');
        final missing = gameVersions.where((gv) => knownGameVersions.contains(gv) && !mod.gameVersions.contains(gv));
        for (final gv in missing) {
          final local = config.mods.where(
            (m) => m.id == name || (m.identity != null && beatmods.lookup(_ref(m.identity!)) == mod),
          );
          _warnings.add(switch (local.toList()) {
            [final m, ...] => '$label: BeatMods has no ${mod.name} for $gv; use dependencies.${m.id} = "repo"',
            [] => '$label: BeatMods has no ${mod.name} for $gv, so Encore can\'t install this dependency there',
          });
        }
        return 'beatmods:${mod.id}';
    }
  }

  String _identity(String identity, String modId) => switch (identity.split(':')) {
    ['beatmods', final ref] when ref.isNotEmpty => 'beatmods:${_beatMods(ref, '$modId: identity "$identity"').id}',
    _ => throw BuildError('$modId: identity "$identity" must be beatmods:<name>'),
  };

  BeatModsMod _beatMods(String ref, String what) =>
      beatmods.lookup(ref) ??
      (throw BuildError(switch (beatmods.similar(ref)) {
        [] => '$what is not a verified BeatMods mod for ${knownGameVersions.join(' or ')}',
        final similar => '$what is not a verified BeatMods mod. Did you mean ${similar.join(', ')}?',
      }));

  static String _ref(String identity) => identity.substring(identity.indexOf(':') + 1);

  Future<ArchiveRecord> _record(Mod mod, Release release, String sourceUrl, String label) async {
    final expected = _rehostTarget(mod, release, sourceUrl);
    Uint8List? source;

    var record = switch (cache[sourceUrl]) {
      ArchiveRecord(rehost: Rehost(published: true) && final r) when !_sameTarget(r, expected) => throw BuildError(
        '$label: ${r.repo}@${r.tag}/${r.asset} is already published with ${r.pluginPath}; '
        'revert the change to `plugin`/`version`, or delete that release asset and its cache entry.',
      ),
      ArchiveRecord(rehost: final r?) when !_sameTarget(r, expected) => null,
      final cached => cached,
    };

    if (record == null) {
      _log('downloading $sourceUrl');
      source = await github.download(sourceUrl);
      record = switch (payloadKind(source, sourceUrl)) {
        PayloadKind.zip => _zipRecord(sourceUrl, source),
        PayloadKind.dll => _rehostRecord(source, expected, label),
      };
    }

    if (record.rehost case final r? when publish && !r.published) {
      source ??= await github.download(sourceUrl);
      if (sha256Hex(source) != r.sourceSha256) {
        throw BuildError('$label: $sourceUrl changed since it was hashed; re-run with --refresh');
      }
      final zip = storedZip({r.pluginPath: source});
      if (sha256Hex(zip) != record.sha256) {
        throw BuildError('$label: re-packaged zip does not match the recorded hash');
      }
      _log('publishing ${r.repo}@${r.tag}/${r.asset}');
      await github.publishAsset(
        repo: r.repo,
        tag: r.tag,
        name: r.asset,
        bytes: zip,
        releaseBody:
            'Re-packaged for Encore from the original release:\n$sourceUrl\n\n'
            'All credit to ${mod.author ?? 'the mod author'}. Report issues at ${mod.github.let((g) => 'https://github.com/$g/issues') ?? 'the mod\'s own repository'}.',
      );
      record = record.copyWith(rehost: r.asPublished());
    }
    return record;
  }

  ArchiveRecord _zipRecord(String url, Uint8List bytes) {
    final contents = inspectZip(bytes, url);
    return ArchiveRecord(
      downloadUrl: url,
      sha256: sha256Hex(bytes),
      size: bytes.length,
      files: contents.files,
      ignored: contents.ignored,
    );
  }

  ArchiveRecord _rehostRecord(Uint8List dll, Rehost? target, String label) {
    if (target == null) {
      throw BuildError('$label is a bare DLL; set `rehost` in [repository] so it can be re-packaged as a zip');
    }
    final zip = storedZip({target.pluginPath: dll});
    return ArchiveRecord(
      downloadUrl: releaseAssetUrl(target.repo, target.tag, target.asset),
      sha256: sha256Hex(zip),
      size: zip.length,
      files: [(path: target.pluginPath, sha256: sha256Hex(dll))],
      rehost: Rehost(
        repo: target.repo,
        tag: target.tag,
        asset: target.asset,
        pluginPath: target.pluginPath,
        sourceSha256: sha256Hex(dll),
        published: false,
      ),
    );
  }

  Rehost? _rehostTarget(Mod mod, Release release, String sourceUrl) {
    final repo = config.repository.rehost;
    if (repo == null) return null;
    final fileName = Uri.decodeComponent(Uri.parse(sourceUrl).pathSegments.last);
    final base = fileName.toLowerCase().endsWith('.dll') ? fileName.substring(0, fileName.length - 4) : fileName;
    return Rehost(
      repo: repo,
      tag: '${mod.id}-${release.version}',
      asset: '$base.zip',
      pluginPath: mod.pluginPath,
      sourceSha256: '',
      published: false,
    );
  }

  bool _sameTarget(Rehost a, Rehost? b) =>
      b != null && a.repo == b.repo && a.tag == b.tag && a.asset == b.asset && a.pluginPath == b.pluginPath;
}

extension<T extends Object> on T? {
  R? let<R>(R Function(T) f) => switch (this) {
    final T value => f(value),
    null => null,
  };
}
