import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';

import 'config.dart';

String sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

enum PayloadKind { zip, dll }

PayloadKind payloadKind(Uint8List bytes, String label) => switch (bytes) {
  [0x50, 0x4B, 0x03, 0x04, ...] => PayloadKind.zip, // "PK\x03\x04"
  [0x4D, 0x5A, ...] => PayloadKind.dll, // "MZ"
  _ => throw BuildError('$label is neither a zip archive nor a DLL'),
};

typedef FileHash = ({String path, String sha256});

typedef ZipContents = ({List<FileHash> files, List<String> ignored});

ZipContents inspectZip(Uint8List bytes, String label) {
  final Archive archive;
  try {
    archive = ZipDecoder().decodeBytes(bytes);
  } on Object catch (e) {
    throw BuildError('$label: could not read zip ($e)');
  }

  final files = <FileHash>[];
  final ignored = <String>[];
  for (final entry in archive.files.where((f) => f.isFile)) {
    final path = normalisePath(entry.name, label);
    switch (path.toLowerCase()) {
      case final p when p.startsWith('plugins/') || p.startsWith('libs/'):
        files.add((path: path, sha256: sha256Hex(entry.content)));
      default:
        ignored.add(path);
    }
  }
  if (files.isEmpty) {
    throw BuildError(
      '$label: no files under Plugins/ or Libs/. Archive contains: ${ignored.isEmpty ? '(nothing?)' : ignored.join(', ')}',
    );
  }
  files.sort((a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()));
  ignored.sort();
  return (files: files, ignored: ignored);
}

String normalisePath(String raw, String label) {
  final parts = <String>[];
  for (final segment in raw.replaceAll(r'\', '/').split('/')) {
    switch (segment) {
      case '' || '.':
        continue;
      case '..' when parts.isEmpty:
        throw BuildError('$label: unsafe archive entry "$raw"');
      case '..':
        parts.removeLast();
      default:
        parts.add(segment);
    }
  }
  if (parts.isEmpty) throw BuildError('$label: empty archive entry "$raw"');
  return parts.join('/');
}

Uint8List storedZip(Map<String, Uint8List> entries) {
  const dosTime = 0;
  const dosDate = (0 << 9) | (1 << 5) | 1;

  final out = BytesBuilder(copy: false);
  final central = BytesBuilder(copy: false);
  final names = entries.keys.toList()..sort();

  for (final name in names) {
    final data = entries[name]!;
    final nameBytes = utf8.encode(name);
    final crc = getCrc32(data);
    final offset = out.length;

    out.add(
      _le([
        (0x04034b50, 4),
        (20, 2),
        (0x0800, 2),
        (0, 2),
        (dosTime, 2),
        (dosDate, 2),
        (crc, 4),
        (data.length, 4),
        (data.length, 4),
        (nameBytes.length, 2),
        (0, 2),
      ]),
    );
    out
      ..add(nameBytes)
      ..add(data);

    central
      ..add(
        _le([
          (0x02014b50, 4),
          (20, 2),
          (20, 2),
          (0x0800, 2),
          (0, 2),
          (dosTime, 2),
          (dosDate, 2),
          (crc, 4),
          (data.length, 4),
          (data.length, 4),
          (nameBytes.length, 2),
          (0, 2),
          (0, 2),
          (0, 2),
          (0, 2),
          (0, 4),
          (offset, 4),
        ]),
      )
      ..add(nameBytes);
  }

  final centralOffset = out.length;
  final centralBytes = central.takeBytes();
  out
    ..add(centralBytes)
    ..add(
      _le([
        (0x06054b50, 4),
        (0, 2),
        (0, 2),
        (names.length, 2),
        (names.length, 2),
        (centralBytes.length, 4),
        (centralOffset, 4),
        (0, 2),
      ]),
    );
  return out.takeBytes();
}

Uint8List _le(List<(int, int)> fields) {
  final bytes = BytesBuilder(copy: false);
  for (final (value, width) in fields) {
    final data = ByteData(width);
    switch (width) {
      case 2:
        data.setUint16(0, value, Endian.little);
      case 4:
        data.setUint32(0, value, Endian.little);
      default:
        throw ArgumentError.value(width, 'width');
    }
    bytes.add(data.buffer.asUint8List());
  }
  return bytes.takeBytes();
}
