/// SemVer 2.0 identity. Build metadata is preserved for package validation
/// and ignored for precedence.
class ReleaseVersion implements Comparable<ReleaseVersion> {
  ReleaseVersion._(this.text, this.core, this.prerelease, this.build);

  static final _format = RegExp(
    r'^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)'
    r'(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?'
    r'(?:\+([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?$',
  );
  static final _digits = RegExp(r'^[0-9]+$');

  final String text;
  final List<String> core;
  final List<String> prerelease;
  final String? build;

  bool get isPrerelease => prerelease.isNotEmpty;

  /// The PE version's four numeric components are unsigned 16-bit integers.
  /// Previous releases can omit the build number in the GitHub tag.
  bool get supportsWindowsPackage =>
      core.every(_fitsPeVersion) && (build == null || _fitsPeVersion(build!));

  static ReleaseVersion? parse(String text, {bool tag = false}) {
    final version = tag && text.startsWith('v') ? text.substring(1) : text;
    final fields = _format.firstMatch(version);
    if (fields == null || fields.end != version.length) return null;
    final pre = fields[4]?.split('.') ?? const <String>[];
    if (pre.any(
      (p) => p.length > 1 && p.startsWith('0') && _digits.hasMatch(p),
    )) {
      return null;
    }
    return ReleaseVersion._(
      version,
      List.unmodifiable([fields[1]!, fields[2]!, fields[3]!]),
      List.unmodifiable(pre),
      fields[5],
    );
  }

  static bool _fitsPeVersion(String text) =>
      _digits.hasMatch(text) &&
      (int.tryParse(text) ?? 65536) <= 65535 &&
      (text.length == 1 || !text.startsWith('0'));

  static int _compareNumbers(String a, String b) {
    final length = a.length.compareTo(b.length);
    return length == 0 ? a.compareTo(b) : length;
  }

  @override
  int compareTo(ReleaseVersion other) {
    for (var i = 0; i < core.length; i++) {
      final order = _compareNumbers(core[i], other.core[i]);
      if (order != 0) return order;
    }
    if (isPrerelease != other.isPrerelease) return isPrerelease ? -1 : 1;
    for (var i = 0; i < prerelease.length && i < other.prerelease.length; i++) {
      final a = prerelease[i];
      final b = other.prerelease[i];
      final aNumber = _digits.hasMatch(a);
      final bNumber = _digits.hasMatch(b);
      if (aNumber != bNumber) return aNumber ? -1 : 1;
      final order = aNumber ? _compareNumbers(a, b) : a.compareTo(b);
      if (order != 0) return order;
    }
    return prerelease.length.compareTo(other.prerelease.length);
  }
}
