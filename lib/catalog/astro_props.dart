import 'dart:convert';

import 'package:html/dom.dart';

// Astro pages hand their data to interactive components as JSON in the "props" attribute of an <astro-island>. Every value is wrapped as [type, value]: 0 is a plain value (or an object whose values are wrapped too) and 1 is a list of wrapped values.
class AstroProps {
  // Props of the first island whose component URL contains [component], unwrapped into plain maps and lists. Null when there is no such island.
  static dynamic read(Document doc, String component) {
    for (final island in doc.querySelectorAll('astro-island')) {
      final url = island.attributes['component-url'] ?? '';
      if (component.isNotEmpty && !url.contains(component)) continue;

      final raw = island.attributes['props'];
      if (raw == null || raw.isEmpty) continue;
      try {
        return unwrap(jsonDecode(raw));
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  static dynamic unwrap(dynamic v) {
    if (v is List && v.length == 2 && (v[0] == 0 || v[0] == 1)) {
      if (v[0] == 1) return [for (final x in (v[1] as List)) unwrap(x)];
      return unwrap(v[1]);
    }
    if (v is Map) return {for (final e in v.entries) e.key: unwrap(e.value)};
    return v;
  }
}