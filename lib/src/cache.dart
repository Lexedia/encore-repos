import 'zip.dart';

final class Rehost {
  Rehost({
    required this.repo,
    required this.tag,
    required this.asset,
    required this.pluginPath,
    required this.sourceSha256,
    required this.published,
  });

  final String repo;
  final String tag;
  final String asset;
  final String pluginPath;
  final String sourceSha256;
  final bool published;

  Rehost asPublished() =>
      Rehost(repo: repo, tag: tag, asset: asset, pluginPath: pluginPath, sourceSha256: sourceSha256, published: true);

  Map<String, Object?> toJson() => {
    'repo': repo,
    'tag': tag,
    'asset': asset,
    'pluginPath': pluginPath,
    'sourceSha256': sourceSha256,
    'published': published,
  };

  static Rehost? fromJson(Object? json) => switch (json) {
    {
      'repo': String repo,
      'tag': String tag,
      'asset': String asset,
      'pluginPath': String pluginPath,
      'sourceSha256': String sourceSha256,
      'published': bool published,
    } =>
      Rehost(
        repo: repo,
        tag: tag,
        asset: asset,
        pluginPath: pluginPath,
        sourceSha256: sourceSha256,
        published: published,
      ),
    _ => null,
  };
}

final class ArchiveRecord {
  ArchiveRecord({
    required this.downloadUrl,
    required this.sha256,
    required this.size,
    required this.files,
    this.ignored = const [],
    this.rehost,
    this.resolvedFrom,
  });

  final String downloadUrl;
  final String sha256;
  final int size;
  final List<FileHash> files;
  final List<String> ignored;
  final Rehost? rehost;

  final String? resolvedFrom;

  ArchiveRecord copyWith({Rehost? rehost, String? resolvedFrom}) => ArchiveRecord(
    downloadUrl: downloadUrl,
    sha256: sha256,
    size: size,
    files: files,
    ignored: ignored,
    rehost: rehost ?? this.rehost,
    resolvedFrom: resolvedFrom ?? this.resolvedFrom,
  );

  Map<String, Object?> toJson() => {
    'downloadUrl': downloadUrl,
    'sha256': sha256,
    'size': size,
    'files': [
      for (final f in files) {'path': f.path, 'sha256': f.sha256},
    ],
    if (ignored.isNotEmpty) 'ignored': ignored,
    if (rehost case final r?) 'rehost': r.toJson(),
    'resolvedFrom': ?resolvedFrom,
  };

  static ArchiveRecord? fromJson(Object? json) {
    if (json case {
      'downloadUrl': String downloadUrl,
      'sha256': String sha256,
      'size': int size,
      'files': List<Object?> rawFiles,
    }) {
      final files = [
        for (final f in rawFiles)
          if (f case {'path': String path, 'sha256': String hash}) (path: path, sha256: hash) else null,
      ];
      if (files.contains(null)) return null;
      final rehost = Rehost.fromJson(json['rehost']);
      if (json['rehost'] != null && rehost == null) return null;
      return ArchiveRecord(
        downloadUrl: downloadUrl,
        sha256: sha256,
        size: size,
        files: files.nonNulls.toList(),
        ignored: switch (json['ignored']) {
          List<Object?> l => l.whereType<String>().toList(),
          _ => const [],
        },
        rehost: rehost,
        resolvedFrom: switch (json['resolvedFrom']) {
          String s => s,
          _ => null,
        },
      );
    }
    return null;
  }
}
