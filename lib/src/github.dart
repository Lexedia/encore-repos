import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'config.dart';
import 'zip.dart';

const _userAgent = 'encore-repo-builder';

final class GitHub {
  GitHub({http.Client? client, this.token}) : _client = client ?? http.Client();

  final http.Client _client;
  final String? token;

  void close() => _client.close();

  Map<String, String> _headers({bool api = false}) => {
    'User-Agent': _userAgent,
    if (api) 'Accept': 'application/vnd.github+json',
    if (api) 'X-GitHub-Api-Version': '2022-11-28',
    if (api && token != null) 'Authorization': 'Bearer $token',
  };

  Future<Uint8List> download(String url) async {
    final res = await _client.get(Uri.parse(url), headers: _headers());
    return switch (res.statusCode) {
      200 => res.bodyBytes,
      final code => throw BuildError('GET $url failed: HTTP $code'),
    };
  }

  Future<Object?> _api(String method, String url, {Object? body, Uint8List? bytes, String? contentType}) async {
    final req = http.Request(method, Uri.parse(url))..headers.addAll(_headers(api: true));
    switch ((body, bytes)) {
      case (final Object json, null):
        req
          ..headers['Content-Type'] = 'application/json'
          ..body = jsonEncode(json);
      case (null, final Uint8List raw):
        req
          ..headers['Content-Type'] = contentType ?? 'application/octet-stream'
          ..bodyBytes = raw;
      case (null, null):
        break;
      case _:
        throw ArgumentError('pass either body or bytes');
    }
    final res = await http.Response.fromStream(await _client.send(req));
    return switch (res.statusCode) {
      >= 200 && < 300 => res.body.isEmpty ? null : jsonDecode(res.body),
      404 => null,
      final code => throw BuildError('$method $url failed: HTTP $code ${res.body}'),
    };
  }

  Future<String> resolveAsset(String repo, String tag, String? pattern) async {
    if (pattern != null && !_isGlob(pattern)) {
      return releaseAssetUrl(repo, tag, pattern);
    }
    final release = await _api('GET', 'https://api.github.com/repos/$repo/releases/tags/${Uri.encodeComponent(tag)}');
    final assets = switch (release) {
      {'assets': List<Object?> assets} => [
        for (final a in assets)
          if (a case {'name': String name, 'browser_download_url': String url}) (name: name, url: url),
      ],
      null => throw BuildError('$repo has no release tagged "$tag"'),
      _ => throw BuildError('$repo@$tag: unexpected API response'),
    };

    final matcher = pattern == null ? _glob('*.zip') : _glob(pattern);
    var matches = assets.where((a) => matcher.hasMatch(a.name)).toList();
    if (pattern == null && matches.isEmpty) {
      matches = assets.where((a) => _glob('*.dll').hasMatch(a.name)).toList();
    }
    return switch (matches) {
      [final only] => only.url,
      _ => throw BuildError(
        '$repo@$tag: expected exactly one asset matching "${pattern ?? '*.zip or *.dll'}", '
        'found ${matches.length}. Assets: ${assets.map((a) => a.name).join(', ')}. Set `asset` to pick one.',
      ),
    };
  }

  Future<void> publishAsset({
    required String repo,
    required String tag,
    required String name,
    required Uint8List bytes,
    required String releaseBody,
  }) async {
    if (token == null) throw BuildError('publishing to $repo needs GITHUB_TOKEN');

    final base = 'https://api.github.com/repos/$repo/releases';
    final release =
        await _api('GET', '$base/tags/${Uri.encodeComponent(tag)}') ??
        await _api('POST', base, body: {'tag_name': tag, 'name': tag, 'body': releaseBody, 'make_latest': 'false'});

    final (id, assets) = switch (release) {
      {'id': int id, 'assets': List<Object?> assets} => (id, assets),
      _ => throw BuildError('$repo: could not create release $tag'),
    };

    for (final asset in assets) {
      if (asset case {'name': final String existing, 'browser_download_url': String url} when existing == name) {
        final current = await download(url);
        if (sha256Hex(current) == sha256Hex(bytes)) return;
        throw BuildError(
          '$repo@$tag already has a different "$name". Delete that asset by hand if it should be replaced.',
        );
      }
    }

    await _api(
      'POST',
      'https://uploads.github.com/repos/$repo/releases/$id/assets?name=${Uri.encodeQueryComponent(name)}',
      bytes: bytes,
      contentType: 'application/zip',
    );
  }
}

String releaseAssetUrl(String repo, String tag, String asset) =>
    'https://github.com/$repo/releases/download/${Uri.encodeComponent(tag)}/${Uri.encodeComponent(asset)}';

bool _isGlob(String s) => s.contains(RegExp(r'[*?]'));

RegExp _glob(String pattern) {
  final regex = pattern
      .split('')
      .map(
        (c) => switch (c) {
          '*' => '.*',
          '?' => '.',
          _ => RegExp.escape(c),
        },
      );
  return RegExp('^${regex.join()}\$', caseSensitive: false);
}
