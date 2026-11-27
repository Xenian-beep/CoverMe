// Turns the ways sites write "when" into milliseconds since the epoch: ISO timestamps ("2026-11-13T18:03:41.916Z"), epoch numbers, relative text ("16 hours, 4 minutes", "8 days ago", "just now") and dates ("November 20, 2026"). Returns 0 when it can't tell.
class ReleaseTime {
  static const Map<String, int> _unitMs = {
    'second': 1000,
    'sec': 1000,
    'minute': 60 * 1000,
    'min': 60 * 1000,
    'hour': 60 * 60 * 1000,
    'hr': 60 * 60 * 1000,
    'day': 24 * 60 * 60 * 1000,
    'week': 7 * 24 * 60 * 60 * 1000,
    'month': 30 * 24 * 60 * 60 * 1000,
    'year': 365 * 24 * 60 * 60 * 1000,
  };

  static const List<String> _months = [
    'jan', 'feb', 'mar', 'apr', 'may', 'jun',
    'jul', 'aug', 'sep', 'oct', 'nov', 'dec',
  ];

  // [now] exists so tests can pin the clock.
  static int parse(String text, {DateTime? now}) {
    final t = text.trim();
    if (t.isEmpty) return 0;
    final clock = (now ?? DateTime.now()).millisecondsSinceEpoch;

    // Epoch seconds or milliseconds.
    final n = int.tryParse(t);
    if (n != null) {
      if (n > 100000000000) return n;
      if (n > 1000000000) return n * 1000;
      return 0;
    }

    final iso = DateTime.tryParse(t);
    if (iso != null) return iso.millisecondsSinceEpoch;

    final lower = t.toLowerCase();
    if (lower == 'just now' || lower == 'now' || lower == 'new') return clock;
    if (lower == 'yesterday') return clock - _unitMs['day']!;

    // Relative: every "<number> <unit>" pair is added up.
    final pairs = RegExp(
            r'(\d+)\s*(second|sec|minute|min|hour|hr|day|week|month|year)s?\b')
        .allMatches(lower)
        .toList();
    if (pairs.isNotEmpty) {
      var ago = 0;
      for (final m in pairs) {
        ago += int.parse(m.group(1)!) * _unitMs[m.group(2)!]!;
      }
      return clock - ago;
    }

    // "November 20, 2026" / "Nov 20th 2026"
    var d = RegExp(r'([a-z]{3,9})\.?\s+(\d{1,2})(?:st|nd|rd|th)?,?\s+(\d{4})')
        .firstMatch(lower);
    if (d != null) {
      final month = _months.indexOf(d.group(1)!.substring(0, 3));
      if (month >= 0) {
        return DateTime.utc(
                int.parse(d.group(3)!), month + 1, int.parse(d.group(2)!))
            .millisecondsSinceEpoch;
      }
    }

    // "20 November 2026"
    d = RegExp(r'(\d{1,2})(?:st|nd|rd|th)?\s+([a-z]{3,9})\.?,?\s+(\d{4})')
        .firstMatch(lower);
    if (d != null) {
      final month = _months.indexOf(d.group(2)!.substring(0, 3));
      if (month >= 0) {
        return DateTime.utc(
                int.parse(d.group(3)!), month + 1, int.parse(d.group(1)!))
            .millisecondsSinceEpoch;
      }
    }
    return 0;
  }
}