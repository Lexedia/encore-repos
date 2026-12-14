/// Releases that are a bare DLL are re-packaged as `Plugins/<plugin>` in a
/// zip and hosted on this repository's own GitHub releases (with --publish).
library;

import 'dart:convert';
import 'dart:io';

import 'package:encore_repos/encore_repos.dart';
import 'package:http/http.dart' as http;

const _usage = '''
Usage: dart run bin/build.dart [options]

  --check     Exit 1 if index.json is out of date (writes nothing).
  --refresh   Ignore cache/archives.json and download everything again.
  --publish   Upload re-packaged DLLs that aren't hosted yet (needs GITHUB_TOKEN).
  -h, --help  Show this help.

GITHUB_TOKEN also raises the GitHub API rate limit for `asset` globs.''';

Future<void> main(List<String> args) async {
  var (check, refresh, publish) = (false, false, false);
  for (final arg in args) {
    switch (arg) {
      case '--check':
        check = true;
      case '--refresh':
        refresh = true;
      case '--publish':
        publish = true;
      case '-h' || '--help':
        print(_usage);
        return;
      case final other:
        stderr.writeln('unknown option $other\n\n$_usage');
        exitCode = 64;
        return;
    }
  }
  if (check && publish) {
    stderr.writeln('--check and --publish can\'t be combined');
    exitCode = 64;
    return;
  }

  final root = Directory.current;
  final indexFile = File('${root.path}/index.json');
  final cacheFile = File('${root.path}/cache/archives.json');

  final token = switch (Platform.environment['GITHUB_TOKEN']) {
    final t? when t.isNotEmpty => t,
    _ => null,
  };
  if (publish && token == null) {
    stderr.writeln('--publish needs GITHUB_TOKEN');
    exitCode = 64;
    return;
  }
  final client = http.Client();
  final github = GitHub(client: client, token: token);

  try {
    final config = await Config.load(root);
    final beatmods = await BeatModsIndex.fetch(client, knownGameVersions);
    final builder = Builder(
      config: config,
      github: github,
      beatmods: beatmods,
      cache: refresh ? {} : await _readCache(cacheFile),
      publish: publish,
      log: (line) => stderr.writeln('  $line'),
    );
    final (:listing, :cache, :warnings) = await builder.build();

    for (final warning in warnings) {
      stderr.writeln('warning: $warning');
    }

    final index = _json(listing);
    if (check) {
      final current = await indexFile.exists() ? await indexFile.readAsString() : '';
      if (current != index) {
        stderr.writeln('error: index.json is out of date; run `dart run bin/build.dart`');
        exitCode = 1;
      } else {
        print('index.json is up to date');
      }
      return;
    }

    await indexFile.writeAsString(index);
    await cacheFile.parent.create(recursive: true);
    final sortedCache = {for (final url in cache.keys.toList()..sort()) url: cache[url]!.toJson()};
    await cacheFile.writeAsString(_json(sortedCache));

    final packages = listing['packages'] as List;
    final versions = packages.fold<int>(0, (n, p) => n + ((p as Map)['versions'] as List).length);
    final unpublished = cache.values
        .where(
          (r) => switch (r.rehost) {
            Rehost(published: false) => true,
            _ => false,
          },
        )
        .length;
    print('wrote index.json: ${packages.length} packages, $versions versions');
    if (unpublished > 0) {
      print('$unpublished re-packaged DLL(s) not uploaded yet; CI uploads them with --publish');
    }
  } on BuildError catch (e) {
    stderr.writeln('error: $e');
    exitCode = 1;
  } finally {
    github.close();
  }
}

Future<Map<String, ArchiveRecord>> _readCache(File file) async {
  if (!await file.exists()) return {};
  return switch (jsonDecode(await file.readAsString())) {
    Map<String, Object?> entries => {
      for (final MapEntry(:key, :value) in entries.entries) key: ?ArchiveRecord.fromJson(value),
    },
    _ => {},
  };
}

String _json(Object? value) => '${const JsonEncoder.withIndent('  ').convert(value)}\n';
