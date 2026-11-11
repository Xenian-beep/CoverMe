class DiscoverQuery {
  final String text;
  final Set<String> genres; 
  final bool matchAllGenres;
  final Set<String> types; 
  final Set<String> statuses; 

  const DiscoverQuery({
    this.text = '',
    this.genres = const {},
    this.matchAllGenres = true,
    this.types = const {},
    this.statuses = const {},
  });

  bool get hasFilters =>
      genres.isNotEmpty || types.isNotEmpty || statuses.isNotEmpty;

  DiscoverQuery copyWith({
    String? text,
    Set<String>? genres,
    bool? matchAllGenres,
    Set<String>? types,
    Set<String>? statuses,
  }) {
    return DiscoverQuery(
      text: text ?? this.text,
      genres: genres ?? this.genres,
      matchAllGenres: matchAllGenres ?? this.matchAllGenres,
      types: types ?? this.types,
      statuses: statuses ?? this.statuses,
    );
  }
}