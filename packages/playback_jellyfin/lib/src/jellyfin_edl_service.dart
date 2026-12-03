import 'dart:convert';
import 'dart:typed_data';

import 'package:playback_core/playback_core.dart';
import 'package:server_core/server_core.dart';

class JellyfinEdlException implements Exception {
  const JellyfinEdlException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// Retrieves the signed-in user's Simple EDL for the selected video version.
class JellyfinEdlService {
  static final _guid = RegExp(
    r'^(?:[0-9a-f]{32}|[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})$',
    caseSensitive: false,
  );
  static const _maxContentBytes = 1024 * 1024;

  final MediaServerClient _client;

  JellyfinEdlService(this._client);

  /// An absent plugin or sidecar has no playback policy. A source with a
  /// non-GUID identifier cannot use the plugin's version-specific route.
  Future<EdlPlaybackPolicy?> load(String itemId, String? mediaSourceId) async {
    if (!_guid.hasMatch(itemId) ||
        (mediaSourceId != null && !_guid.hasMatch(mediaSourceId))) {
      return null;
    }
    final api = _client.playbackApi;
    if (api is! EdlExportApi) return null;

    final EdlExportResponse response;
    try {
      response = await (api as EdlExportApi).getEdlExport(
        itemId,
        mediaSourceId: mediaSourceId,
      );
    } on Exception {
      throw const JellyfinEdlException(
        'Could not reach the Jellyfin-EDL plugin.',
      );
    }

    final (statusCode: statusCode, bytes: bytes) = response;
    if (statusCode == 404) return null;
    if (statusCode != 200) {
      final details = statusCode == 422 ? _validationDetails(bytes) : null;
      throw JellyfinEdlException(
        [
          'The Jellyfin-EDL plugin returned HTTP ${statusCode ?? "unknown"}.',
          ?details,
        ].join('\n'),
        statusCode: statusCode,
      );
    }
    if (bytes.length > _maxContentBytes) {
      throw const JellyfinEdlException('The Simple EDL file exceeds 1 MiB.');
    }

    final String text;
    try {
      text = _decodeEdl(bytes);
    } on FormatException {
      throw const JellyfinEdlException(
        'The Simple EDL text could not be decoded.',
      );
    }
    try {
      return EdlPlaybackPolicy.parse(text);
    } on FormatException catch (error) {
      throw JellyfinEdlException(error.message);
    }
  }

  static String? _validationDetails(List<int> bytes) {
    if (bytes.length > _maxContentBytes) return null;
    try {
      final json = jsonDecode(utf8.decode(bytes));
      if (json is! Map) return null;
      final diagnostics = json['diagnostics'] ?? json['Diagnostics'];
      if (diagnostics is! List) return null;

      final lines = <String>[];
      for (final diagnostic in diagnostics.whereType<Map>().take(5)) {
        final message = diagnostic['message'] ?? diagnostic['Message'];
        if (message is! String || message.trim().isEmpty) continue;
        final line = diagnostic['lineNumber'] ?? diagnostic['LineNumber'];
        final detail = message.length > 300
            ? '${message.substring(0, 300)}…'
            : message;
        lines.add(line is int && line > 0 ? 'Line $line: $detail' : detail);
      }
      return lines.isEmpty ? null : lines.join('\n');
    } on FormatException {
      return null;
    }
  }

  // The plugin returns the original bytes even for files with a non-UTF-8 BOM.
  static String _decodeEdl(List<int> bytes) {
    if (bytes.length < 2) return utf8.decode(bytes);
    final bom = (bytes[0] << 8) | bytes[1];
    if (bom != 0 && bom != 0xfffe && bom != 0xfeff) return utf8.decode(bytes);

    final data = ByteData.sublistView(
      bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
    );
    final signature = data.lengthInBytes >= 4 ? data.getUint32(0) : null;
    return switch (signature) {
      0xfffe0000 => _decodeWide(data, width: 4, endian: Endian.little),
      0x0000feff => _decodeWide(data, width: 4, endian: Endian.big),
      _ when bom == 0xfffe => _decodeWide(
        data,
        width: 2,
        endian: Endian.little,
      ),
      _ when bom == 0xfeff => _decodeWide(data, width: 2, endian: Endian.big),
      _ => utf8.decode(bytes),
    };
  }

  static String _decodeWide(
    ByteData data, {
    required int width,
    required Endian endian,
  }) {
    if (data.lengthInBytes % width != 0) {
      throw const FormatException('Incomplete EDL Unicode code unit.');
    }
    final units = <int>[];
    for (var offset = width; offset < data.lengthInBytes; offset += width) {
      final value = width == 2
          ? data.getUint16(offset, endian)
          : data.getUint32(offset, endian);
      if (width == 4 &&
          (value > 0x10ffff || (value >= 0xd800 && value <= 0xdfff))) {
        throw const FormatException('Invalid EDL Unicode code point.');
      }
      units.add(value);
    }
    return String.fromCharCodes(units);
  }
}
