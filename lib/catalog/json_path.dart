// Reads values out of decoded JSON with a simple dotted path: "genres.*.name" collects the name of every genre, "latest_chapters.0.number" takes the first chapter's number. An empty path means the value itself.
class JsonPath {
  static dynamic get(dynamic node, String path) {
    if (path.isEmpty) return node;
    return _walk(node, path.split('.'));
  }

  static dynamic _walk(dynamic node, List<String> keys) {
    if (keys.isEmpty) return node;
    final key = keys.first;
    final rest = keys.sublist(1);

    if (key == '*') {
      if (node is! List) return const [];
      return [for (final item in node) _walk(item, rest)]
          .where((v) => v != null)
          .toList();
    }
    if (node is List) {
      final i = int.tryParse(key);
      if (i == null || i < 0 || i >= node.length) return null;
      return _walk(node[i], rest);
    }
    if (node is Map) return _walk(node[key], rest);
    return null;
  }

  static String text(dynamic node, String path) {
    if (path.isEmpty) return '';
    final v = get(node, path);
    return v == null ? '' : v.toString().trim();
  }

  static List<String> strings(dynamic node, String path) {
    if (path.isEmpty) return const [];
    final v = get(node, path);
    if (v is List) {
      return [
        for (final x in v)
          if (x != null && x.toString().trim().isNotEmpty) x.toString().trim(),
      ];
    }
    final s = v?.toString().trim() ?? '';
    return s.isEmpty ? const [] : [s];
  }

  static double number(dynamic node, String path) {
    if (path.isEmpty) return 0;
    final v = get(node, path);
    if (v is num) return v.toDouble();
    return double.tryParse(v?.toString() ?? '') ?? 0;
  }
}