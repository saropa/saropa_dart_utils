import 'package:meta/meta.dart';

/// HTTPS URI scheme identifier.
const String _schemeHttps = 'https';

/// HTTP URI scheme identifier.
const String _schemeHttp = 'http';

/// Common image file extensions supported by Flutter.
const Set<String> flutterImageExtensions = <String>{
  '.png',
  '.jpg',
  '.jpeg',
  '.webp',
  '.gif',
  '.bmp',
  // cspell: ignore wbmp
  '.wbmp',
};

/// Extension methods for URI manipulation.
extension UriExtensions on Uri {
  /// Returns a new URI with the query removed, including its `?` delimiter.
  ///
  /// When [removeFragment] is `true` (default), the fragment and its `#` are
  /// also removed.
  ///
  /// Example:
  /// ```dart
  /// Uri.parse('https://x.com/a?q=1#top').removeQuery(); // https://x.com/a
  /// ```
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  Uri removeQuery({bool removeFragment = true}) {
    // replace(query: '') keeps an empty component, which still prints its
    // delimiter, so both components have to be dropped rather than emptied.
    Uri result = this.removeFragment();
    if (result.hasQuery) {
      // Uri has no removeQuery of its own. With the fragment gone, everything
      // from the first '?' is the query (earlier parts percent-encode '?').
      final String text = result.toString();
      // tryParse instead of parse: the prefix of an already-valid Uri is valid,
      // but a throw here would break a non-throwing API, so fall back to the
      // fragment-less URI. No scheme check: removeQuery works on an existing Uri
      // (relative references are legal) and the output keeps the input's scheme.
      // ignore: saropa_lints/require_url_validation -- input is an already-parsed Uri, so tryParse only re-parses a valid prefix
      result = Uri.tryParse(text.substring(0, text.indexOf('?'))) ?? result;
    }
    // Put the original fragment back only when the caller asked to keep it.
    if (removeFragment || !hasFragment) return result;
    return result.replace(fragment: fragment);
  }

  /// Returns true if this URI points to an image file.
  ///
  /// Checks if the file extension matches common image formats.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool get isImageUri {
    final String filePath = path.split('/').lastOrNull ?? '';
    if (filePath.isEmpty) {
      return false;
    }

    final int dotIndex = filePath.lastIndexOf('.');
    if (dotIndex == -1) {
      return false;
    }

    // Code-unit substring: `dotIndex` comes from `lastIndexOf` (code units), so
    // the grapheme-indexed substringSafe sliced at the wrong spot for filenames
    // containing astral characters before the dot.
    final String extension = filePath.substring(dotIndex).toLowerCase();

    return flutterImageExtensions.contains(extension);
  }

  /// Returns the file name from this URI path, or `null` if the path is empty.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  String? get fileName {
    if (path.isEmpty) {
      return null;
    }

    final String lastSegment = path.split('/').lastOrNull ?? '';

    return lastSegment.isEmpty ? null : lastSegment;
  }

  /// Returns the file extension from this URI path, or `null` if none exists.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  String? get fileExtension {
    final String? name = fileName;
    if (name == null) {
      return null;
    }

    final int dotIndex = name.lastIndexOf('.');
    if (dotIndex == -1 || dotIndex == name.length - 1) {
      return null;
    }

    // Code-unit substring to match the code-unit `dotIndex` from lastIndexOf.
    return name.substring(dotIndex + 1).toLowerCase();
  }

  /// Returns true if this URI uses HTTPS scheme.
  ///
  /// Example:
  /// ```dart
  /// Uri.parse('https://example.com').isSecure; // true
  /// Uri.parse('http://example.com').isSecure; // false
  /// ```
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool get isSecure => scheme.toLowerCase() == _schemeHttps;

  /// Returns a new URI with the [key] query parameter set to [value].
  ///
  /// If [value] is `null` or empty, the parameter is removed instead. Removing
  /// the last parameter also removes the `?` delimiter.
  ///
  /// **Example:**
  /// ```dart
  /// Uri.parse('https://example.com').addQueryParameter('page', '1');
  /// // Returns: https://example.com?page=1
  /// Uri.parse('https://example.com?a=1').addQueryParameter('b', '2');
  /// // Returns: https://example.com?a=1&b=2
  /// ```
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  Uri addQueryParameter(String key, String? value) {
    if (key.isEmpty) {
      return this;
    }

    final Map<String, dynamic> params = Map<String, dynamic>.from(queryParameters);
    if (value == null || value.isEmpty) {
      params.remove(key);
    } else {
      params[key] = value;
    }

    // An empty map would leave a bare '?', so drop the query component instead.
    if (params.isEmpty) return removeQuery(removeFragment: false);

    return replace(queryParameters: params);
  }

  /// Returns `true` if this URI has a query parameter named [key].
  ///
  /// **Example:**
  /// ```dart
  /// Uri.parse('https://example.com?page=1').hasQueryParameter('page'); // true
  /// Uri.parse('https://example.com?page=1').hasQueryParameter('limit'); // false
  /// ```
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool hasQueryParameter(String key) => queryParameters.containsKey(key);

  /// Returns the value of the [key] query parameter, or `null` if not found.
  ///
  /// **Example:**
  /// ```dart
  /// Uri.parse('https://example.com?page=1').getQueryParameter('page'); // '1'
  /// Uri.parse('https://example.com').getQueryParameter('page'); // null
  /// ```
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  String? getQueryParameter(String key) => queryParameters[key];

  /// Returns a new URI with the host replaced by [newHost], or this URI if
  /// [newHost] is empty.
  ///
  /// **Example:**
  /// ```dart
  /// Uri.parse('https://example.com/path').replaceHost('newdomain.com');
  /// // Returns: https://newdomain.com/path
  /// ```
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  Uri replaceHost(String newHost) {
    if (newHost.isEmpty) {
      return this;
    }

    return replace(host: newHost);
  }
}

/// Extension methods for nullable URI.
extension UriNullableExtensions on Uri? {
  /// Returns true if this URI is null or has an empty path.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool get isUriNullOrEmpty => this?.path.isEmpty ?? true;

  /// Returns true if this URI is not null and has a non-empty path.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool get isNotUriNullOrEmpty => this?.path.isNotEmpty ?? false;
}

/// Utility class for URL operations.
abstract final class UrlExtensions {
  /// Returns [url] parsed as a URI, or `null` if parsing fails.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  static Uri? tryParse(String? url) {
    if (url == null || url.isEmpty) {
      return null;
    }

    return Uri.tryParse(url);
  }

  /// Returns `true` if [url] is a valid URL with a scheme and host.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  static bool isValidUrl(String? url) {
    if (url == null || url.isEmpty) {
      return false;
    }

    final Uri? uri = Uri.tryParse(url);

    return uri != null && uri.hasScheme && uri.host.isNotEmpty;
  }

  /// Returns `true` if [url] is a valid HTTP or HTTPS URL.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  static bool isValidHttpUrl(String? url) {
    if (url == null || url.isEmpty) {
      return false;
    }

    final Uri? uri = Uri.tryParse(url);
    if (uri == null) {
      return false;
    }

    return (uri.scheme == _schemeHttp || uri.scheme == _schemeHttps) && uri.host.isNotEmpty;
  }

  /// Returns the domain (host) extracted from [url], or `null` if invalid.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  static String? extractDomain(String? url) {
    if (url == null || url.isEmpty) {
      return null;
    }

    final Uri? uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) {
      return null;
    }

    return uri.host;
  }
}
