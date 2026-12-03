import 'dart:convert';
// dart:developer log replaces debugPrint: it passes the error and stack trace
// as structured fields instead of printing them as text to stdout.
import 'dart:developer' show log;
// Why and when to remove the avoid_stack_trace_in_production ignores below:
// see the note at the top of lib/json/json_utils.dart.

import 'package:flutter/foundation.dart';
import 'package:meta/meta.dart';

import 'gzip_codec_stub.dart' if (dart.library.io) 'gzip_codec_io.dart';

/// Utility class for Base64 encoding/decoding and text compression.
///
/// Provides methods to compress and decompress text using gzip and Base64 encoding,
/// which is useful for reducing payload sizes when transmitting or storing text data.
///
/// Example usage:
/// ```dart
/// final compressed = Base64Utils.compressText('Hello, World!');
/// final decompressed = Base64Utils.decompressText(compressed!);
/// print(decompressed); // 'Hello, World!'
/// ```
abstract final class Base64Utils {
  /// Compresses a string using gzip and encodes it as Base64.
  ///
  /// This method first encodes the input string to UTF-8, then compresses it
  /// using gzip, and finally encodes the compressed bytes as a Base64 string.
  ///
  /// Returns `null` if:
  /// - The input [value] is empty
  /// - Gzip is unavailable on the current platform (e.g., web)
  /// - An error occurs during compression
  ///
  /// Example:
  /// ```dart
  /// final compressed = Base64Utils.compressText('Hello, World!');
  /// // compressed is a Base64-encoded gzipped string
  /// ```
  ///
  /// See also:
  /// - `decompressText` to reverse this operation
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  static String? compressText(String? value) {
    if (value == null || value.isEmpty) {
      return null;
    }

    try {
      final List<int> encodedJson = utf8.encode(value);
      final List<int>? gzipJson = gzipEncode(encodedJson);
      if (gzipJson == null) {
        return null;
      }

      return base64.encode(gzipJson);
    } on FormatException catch (e, stackTrace) {
      // Structured log instead of debugPrint, so the stack trace is not printed
      // to stdout; the caller still gets null as the failure signal.
      // ignore: saropa_lints/avoid_stack_trace_in_production -- false positive: dart:developer log() is not user-visible
      log('Base64Utils.compressText failed', error: e, stackTrace: stackTrace);

      return null;
    }
  }

  /// Decompresses a Base64-encoded gzipped string back to its original form.
  ///
  /// This method reverses the `compressText` operation by:
  /// 1. Decoding the Base64 string to bytes
  /// 2. Decompressing the gzipped bytes
  /// 3. Decoding the UTF-8 bytes back to a string
  ///
  /// Returns `null` if:
  /// - The input [compressedBase64] is empty
  /// - The input is not valid Base64
  /// - The decoded data is not valid gzip
  /// - Gzip is unavailable on the current platform (e.g., web)
  /// - An error occurs during decompression
  ///
  /// Example:
  /// ```dart
  /// final original = Base64Utils.decompressText(compressedString);
  /// ```
  ///
  /// See also:
  /// - `compressText` to create compressed strings
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  static String? decompressText(String? compressedBase64) {
    if (compressedBase64 == null || compressedBase64.isEmpty) {
      return null;
    }

    try {
      final Uint8List decodedBase64 = base64.decode(compressedBase64);
      final List<int>? decodedGzip = gzipDecode(decodedBase64);
      if (decodedGzip == null) {
        return null;
      }

      return utf8.decode(decodedGzip);
    } on FormatException catch (e, stackTrace) {
      // Structured log instead of debugPrint, so the stack trace is not printed
      // to stdout; the caller still gets null as the failure signal.
      // ignore: saropa_lints/avoid_stack_trace_in_production -- false positive: dart:developer log() is not user-visible
      log('Base64Utils.decompressText failed', error: e, stackTrace: stackTrace);

      return null;
    }
  }
}
