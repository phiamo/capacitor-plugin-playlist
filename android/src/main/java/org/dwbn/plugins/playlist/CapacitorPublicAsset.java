package org.dwbn.plugins.playlist;

/**
 * Maps a WebView-relative path onto Capacitor's {@code public/} asset tree so ExoPlayer can open
 * it. Schemed URLs ({@code http}, {@code https}, {@code file}, {@code content}, {@code asset}, …)
 * are left unchanged, including {@code https://localhost/queued}.
 */
final class CapacitorPublicAsset {

  static final String PUBLIC_ASSET_PREFIX = "asset:///public/";

  private CapacitorPublicAsset() {}

  /**
   * Playback / artwork URI string. {@code null} stays {@code null}; blank stays blank. A
   * schemeless or {@code /}-rooted path without {@code ..} becomes {@code asset:///public/…}.
   */
  static String resolve(String url) {
    if (url == null) {
      return null;
    }
    String trimmed = url.trim();
    if (trimmed.isEmpty()) {
      return trimmed;
    }
    String relative = bundledRelativePath(trimmed);
    return relative == null ? trimmed : PUBLIC_ASSET_PREFIX + relative;
  }

  /**
   * Path relative to Capacitor {@code public/}, or {@code null} when {@code url} should play as
   * given (remote, {@code file://}, {@code content://}, already {@code asset://}, or unsafe).
   */
  static String bundledRelativePath(String url) {
    if (url == null) {
      return null;
    }
    String trimmed = url.trim();
    if (trimmed.isEmpty() || hasScheme(trimmed)) {
      return null;
    }
    String path = stripLeadingPathPrefix(trimmed);
    if (path.isEmpty() || containsDotDotSegment(path)) {
      return null;
    }
    return path;
  }

  private static boolean hasScheme(String url) {
    int colon = url.indexOf(':');
    if (colon <= 0) {
      return false;
    }
    for (int i = 0; i < colon; i++) {
      char c = url.charAt(i);
      if (i == 0) {
        if (!isAsciiLetter(c)) {
          return false;
        }
      } else if (!isAsciiLetter(c) && !isAsciiDigit(c) && c != '+' && c != '-' && c != '.') {
        return false;
      }
    }
    return true;
  }

  private static String stripLeadingPathPrefix(String path) {
    String current = path;
    while (true) {
      if (current.startsWith("./")) {
        current = current.substring(2);
      } else if (current.startsWith("/")) {
        current = current.substring(1);
      } else {
        return current;
      }
    }
  }

  private static boolean containsDotDotSegment(String path) {
    String[] segments = path.split("/");
    for (String segment : segments) {
      if ("..".equals(segment)) {
        return true;
      }
    }
    return false;
  }

  private static boolean isAsciiLetter(char c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
  }

  private static boolean isAsciiDigit(char c) {
    return c >= '0' && c <= '9';
  }
}
