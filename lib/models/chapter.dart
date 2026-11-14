/// One readable copy of a chapter: a specific language on a specific source.
class ChapterVersion {
  final String rawNumber;
  final String title;
  final String language; // lowercase code, e.g. "en", "pt-br"
  final String url;
  final String sourceName;

  const ChapterVersion({
    required this.rawNumber,
    required this.title,
    required this.language,
    required this.url,
    required this.sourceName,
  });
}

/// All versions of one chapter number, across languages and sources.
class ChapterGroup {
  final String number; // normalized; '' = oneshot / extra
  String title;
  final List<ChapterVersion> versions = [];

  ChapterGroup(this.number, {this.title = ''});

  double? get value => double.tryParse(number);
  String get label => number.isEmpty ? 'Oneshot / Extra' : 'Ch. $number';
}

const Map<String, String> _languageNames = {
  'en': 'English',
  'es': 'Spanish',
  'es-la': 'Spanish (Latin America)',
  'pt': 'Portuguese',
  'pt-br': 'Portuguese (Brazil)',
  'fr': 'French',
  'de': 'German',
  'it': 'Italian',
  'ru': 'Russian',
  'id': 'Indonesian',
  'vi': 'Vietnamese',
  'th': 'Thai',
  'tr': 'Turkish',
  'ar': 'Arabic',
  'pl': 'Polish',
  'uk': 'Ukrainian',
  'hi': 'Hindi',
  'bn': 'Bengali',
  'fa': 'Persian',
  'ms': 'Malay',
  'zh': 'Chinese (Simplified)',
  'zh-hk': 'Chinese (Traditional)',
  'ja': 'Japanese',
  'ko': 'Korean',
};

String languageName(String code) =>
    _languageNames[code.toLowerCase()] ?? code.toUpperCase();