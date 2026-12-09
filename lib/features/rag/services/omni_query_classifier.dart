import '../../recipes/models/continent_mapping.dart';
import '../../recipes/models/course.dart';
import '../../recipes/models/cuisine.dart';

enum OmniQueryType { suggestion, collection }

/// Meal-time context extracted from a free-form query.
enum MealContext {
  general, breakfast, lunch, dinner, dessert,
  drink, bread, cheese, cellar, snack, charcuterie
}

class OmniQueryClassification {
  final OmniQueryType type;
  /// Title-cased cuisine terms detected in the query (e.g. ['Italian', 'South African']).
  final List<String>? detectedCuisines;
  final String? detectedCourse;
  final String? detectedIngredient;
  final int? maxTimeMinutes;
  final bool wantsUntried;
  final MealContext mealContext;
  /// Soft course hints derived from vibe markers. Not a hard filter.
  final List<String> preferredCourses;
  /// True when the query signals the user has time for a long project.
  final bool prefersLongProject;
  /// Cuisine to hard-exclude, extracted from aversion phrases (e.g. "sick of Italian").
  /// May name a single cuisine or a whole region (e.g. "asian").
  final String? excludeCuisine;
  /// True when the query asks for recipes the user has not made in a while
  /// ("what haven't I had in a while", "forgotten"). Distinct from
  /// [wantsUntried]: it ranks recipes the user has saved locally, cooked often
  /// and not cooked lately, up. The history is local only; the corpus has none.
  final bool wantsForgotten;
  /// True for cozy / comfort / warm / rainy vibes. Ranks braised and slow
  /// recipes above quick, light ones. Never a hard filter.
  final bool prefersSlowCooked;

  const OmniQueryClassification({
    required this.type,
    this.detectedCuisines,
    this.detectedCourse,
    this.detectedIngredient,
    this.maxTimeMinutes,
    this.wantsUntried = false,
    this.mealContext = MealContext.general,
    this.preferredCourses = const [],
    this.prefersLongProject = false,
    this.excludeCuisine,
    this.wantsForgotten = false,
    this.prefersSlowCooked = false,
  });

  OmniQueryClassification copyWith({
    bool? wantsForgotten,
    bool? prefersSlowCooked,
  }) {
    return OmniQueryClassification(
      type: type,
      detectedCuisines: detectedCuisines,
      detectedCourse: detectedCourse,
      detectedIngredient: detectedIngredient,
      maxTimeMinutes: maxTimeMinutes,
      wantsUntried: wantsUntried,
      mealContext: mealContext,
      preferredCourses: preferredCourses,
      prefersLongProject: prefersLongProject,
      excludeCuisine: excludeCuisine,
      wantsForgotten: wantsForgotten ?? this.wantsForgotten,
      prefersSlowCooked: prefersSlowCooked ?? this.prefersSlowCooked,
    );
  }

  /// Lowercased cuisine list for RPC filter_cuisine calls.
  List<String>? get cuisinesForFilter =>
      detectedCuisines?.map((c) => c.toLowerCase()).toList();

  /// True when the query carries a hard filter: cuisine, course, ingredient,
  /// max time or an excluded cuisine. Hard filters gate results; everything
  /// else only influences ranking.
  bool get hasHardFilters =>
      (detectedCuisines != null && detectedCuisines!.isNotEmpty) ||
      detectedCourse != null ||
      detectedIngredient != null ||
      maxTimeMinutes != null ||
      excludeCuisine != null;

  /// Lowercased cuisine names covered by [excludeCuisine]. A region such as
  /// "asian" expands to every known cuisine in that region so that SQL, which
  /// compares exact names, excludes them too.
  List<String> get excludedCuisineNames {
    final term = excludeCuisine?.trim().toLowerCase();
    if (term == null || term.isEmpty) return const [];
    final names = <String>{term};
    for (final c in Cuisine.all) {
      if (cuisineMatchesTerm(c.name, term)) names.add(c.name.toLowerCase());
    }
    for (final key in ContinentMapping.cuisineToContinent.keys) {
      if (cuisineMatchesTerm(key, term)) names.add(key);
    }
    return names.toList();
  }

  /// True when no structured SQL signals can be derived from this classification.
  /// Used to detect vibe queries that cannot be meaningfully served without a
  /// provider key.
  bool get isUnmappable =>
      preferredCourses.isEmpty &&
      !prefersLongProject &&
      !wantsForgotten &&
      !prefersSlowCooked &&
      excludeCuisine == null &&
      (detectedCuisines == null || detectedCuisines!.isEmpty) &&
      detectedCourse == null &&
      detectedIngredient == null &&
      maxTimeMinutes == null;
}

/// True when [cuisine] is [term] itself or belongs to the region named by
/// [term] (e.g. "Japanese" matches "asian"). Case-insensitive.
bool cuisineMatchesTerm(String? cuisine, String? term) {
  if (cuisine == null || term == null) return false;
  final c = cuisine.trim().toLowerCase();
  final t = term.trim().toLowerCase();
  if (c.isEmpty || t.isEmpty) return false;
  if (c == t) return true;
  return Cuisine.continentFor(cuisine)?.toLowerCase() == t ||
      ContinentMapping.getContinentFromCuisine(c)?.toLowerCase() == t;
}

/// Course slugs eligible for each meal context. Shared by the local omnibar
/// and the Walk-in ranker so both treat meal times identically.
const Map<MealContext, Set<String>> mealContextCourses = {
  MealContext.breakfast: {'brunch'},
  MealContext.lunch: {'mains', 'soups', 'soup', 'sandwiches', 'salad', 'sides', 'standalone'},
  MealContext.dinner: {'mains', 'soups', 'soup', 'sandwiches', 'pizzas', 'smoking',
                       'modernist', 'vegn', 'sides', 'salad'},
  MealContext.dessert: {'desserts'},
  MealContext.bread: {'breads'},
  MealContext.drink: {'drinks'},
  MealContext.cheese: {'cheese'},
  MealContext.cellar: {'cellar'},
  MealContext.snack: {'apps', 'standalone', 'sides', 'salad', 'pickles', 'sandwiches'},
  MealContext.charcuterie: {'cheese', 'pickles'},
};

abstract class OmniQueryClassifier {
  OmniQueryClassification classify(String query);
}

class HeuristicQueryClassifier implements OmniQueryClassifier {
  const HeuristicQueryClassifier();

  static const List<String> _vibeMarkers = [
    'comfort', 'heavy', 'light', 'fresh', 'warm', 'rainy', 'raining', 'weekend',
    'cozy', 'sick of', 'tired of', 'nothing', 'avoid',
  ];

  static const List<String> _suggestionMarkers = [
    'something', 'recommend', 'feel like', 'pick', 'surprise',
  ];

  static const List<String> _collectionMarkers = [
    'show me', 'list', 'browse', 'recipes', 'dishes',
  ];

  static const List<String> _mealContextWords = [
    'dinner', 'lunch', 'breakfast', 'brunch', 'snack', 'supper',
    'tonight', 'today', 'quick', 'easy', 'charcuterie',
  ];

  @override
  OmniQueryClassification classify(String query) {
    final q = query.toLowerCase();
    return _classifyCore(query).copyWith(
      wantsForgotten: _extractWantsForgotten(q),
      prefersSlowCooked: _extractPrefersSlowCooked(q),
    );
  }

  OmniQueryClassification _classifyCore(String query) {
    final q = query.toLowerCase();

    // Pre-compute intent fields from a single pass over the query.
    final mealCtx = _extractMeal(q);
    final rawTime = _extractTime(q);
    final prefersLongProject = _extractPrefersLongProject(q);
    // Apply meal-context time defaults when no explicit time is present.
    // A long-project signal lifts the default ceiling entirely.
    int? resolvedTime = rawTime;
    if (resolvedTime == null && !prefersLongProject) {
      if (mealCtx == MealContext.lunch)      resolvedTime = 40;
      if (mealCtx == MealContext.breakfast)  resolvedTime = 30;
      if (mealCtx == MealContext.snack)      resolvedTime = 15;
    }
    final ingredient = _extractIngredient(q);
    final untried = _extractUntried(q);
    final preferredCourses = _extractPreferredCourses(q);
    final excludeCuisine = _extractExcludeCuisine(q);

    final (:cuisine, :course, :matchCount) = _scanTaxonomy(q, excludeCuisine);

    // Step 0: Cuisine-browse intent.
    // Collect ALL cuisine terms from ContinentMapping that match word boundaries.
    // If at least one matches and no meal-context word is present, return a
    // browse/collection result immediately. Excluded cuisines are skipped so a
    // query never both requires and excludes the same cuisine.
    final List<String> matchedCuisines = [];
    for (final key in ContinentMapping.cuisineToCountry.keys) {
      if (_matchesBoundary(q, key) && !cuisineMatchesTerm(key, excludeCuisine)) {
        matchedCuisines.add(_toTitleCase(key));
      }
    }
    if (matchedCuisines.isNotEmpty &&
        !_mealContextWords.any((w) => _matchesBoundary(q, w))) {
      return OmniQueryClassification(
        type: OmniQueryType.collection,
        detectedCuisines: matchedCuisines,
        detectedCourse: course,
        detectedIngredient: ingredient,
        maxTimeMinutes: resolvedTime,
        wantsUntried: untried,
        mealContext: mealCtx,
        preferredCourses: preferredCourses,
        prefersLongProject: prefersLongProject,
        excludeCuisine: excludeCuisine,
      );
    }

    // Step 1: Vibe/aversion markers → suggestion immediately.
    for (final marker in _vibeMarkers) {
      if (q.contains(marker)) {
        return OmniQueryClassification(
          type: OmniQueryType.suggestion,
          detectedCuisines: cuisine != null ? [_toTitleCase(cuisine)] : null,
          detectedCourse: course,
          detectedIngredient: ingredient,
          maxTimeMinutes: resolvedTime,
          wantsUntried: untried,
          mealContext: mealCtx,
          preferredCourses: preferredCourses,
          prefersLongProject: prefersLongProject,
          excludeCuisine: excludeCuisine,
        );
      }
    }

    // Step 2: Suggestion-intent markers → suggestion.
    // 'a ' uses trailing space to avoid matching mid-word substrings.
    if (q.contains('a ') || _suggestionMarkers.any(q.contains)) {
      return OmniQueryClassification(
        type: OmniQueryType.suggestion,
        detectedCuisines: cuisine != null ? [_toTitleCase(cuisine)] : null,
        detectedCourse: course,
        detectedIngredient: ingredient,
        maxTimeMinutes: resolvedTime,
        wantsUntried: untried,
        mealContext: mealCtx,
        preferredCourses: preferredCourses,
        prefersLongProject: prefersLongProject,
        excludeCuisine: excludeCuisine,
      );
    }

    // Step 3: Collection-intent markers → collection.
    // 'all' is matched as a whole word only.
    if (RegExp(r'\ball\b').hasMatch(q) || _collectionMarkers.any(q.contains)) {
      return OmniQueryClassification(
        type: OmniQueryType.collection,
        detectedCuisines: cuisine != null ? [_toTitleCase(cuisine)] : null,
        detectedCourse: course,
        detectedIngredient: ingredient,
        maxTimeMinutes: resolvedTime,
        wantsUntried: untried,
        mealContext: mealCtx,
        preferredCourses: preferredCourses,
        prefersLongProject: prefersLongProject,
        excludeCuisine: excludeCuisine,
      );
    }

    // Step 4: Taxonomy count.
    // Exactly one distinct taxonomy value → collection with that value populated.
    // Two or more → suggestion with detected values populated where applicable.
    if (matchCount == 1) {
      return OmniQueryClassification(
        type: OmniQueryType.collection,
        detectedCuisines: cuisine != null ? [_toTitleCase(cuisine)] : null,
        detectedCourse: course,
        detectedIngredient: ingredient,
        maxTimeMinutes: resolvedTime,
        wantsUntried: untried,
        mealContext: mealCtx,
        preferredCourses: preferredCourses,
        prefersLongProject: prefersLongProject,
        excludeCuisine: excludeCuisine,
      );
    }
    if (matchCount >= 2) {
      return OmniQueryClassification(
        type: OmniQueryType.suggestion,
        detectedCuisines: cuisine != null ? [_toTitleCase(cuisine)] : null,
        detectedCourse: course,
        detectedIngredient: ingredient,
        maxTimeMinutes: resolvedTime,
        wantsUntried: untried,
        mealContext: mealCtx,
        preferredCourses: preferredCourses,
        prefersLongProject: prefersLongProject,
        excludeCuisine: excludeCuisine,
      );
    }

    // Step 5: Default → suggestion.
    return OmniQueryClassification(
      type: OmniQueryType.suggestion,
      detectedCuisines: cuisine != null ? [_toTitleCase(cuisine)] : null,
      detectedCourse: course,
      detectedIngredient: ingredient,
      maxTimeMinutes: resolvedTime,
      wantsUntried: untried,
      mealContext: mealCtx,
      preferredCourses: preferredCourses,
      prefersLongProject: prefersLongProject,
      excludeCuisine: excludeCuisine,
    );
  }

  MealContext _extractMeal(String q) {
    bool has(String pattern) =>
        RegExp(r'\b(' + pattern + r')\b', caseSensitive: false).hasMatch(q);

    if (has('dessert|sweets?|cake|cookies|pastry')) return MealContext.dessert;
    if (has('drinks?|wine|beer|cocktail|beverages?|thirsty')) return MealContext.drink;
    if (has('charcuterie|board')) return MealContext.charcuterie;
    if (has('cheese')) return MealContext.cheese;
    if (has('cellar')) return MealContext.cellar;
    if (has('bread|sourdough|bak(e|ing)|loaf')) return MealContext.bread;
    if (has('snacks?|nibble|munchies|munch')) return MealContext.snack;
    if (has('breakfast|morning|brunch')) return MealContext.breakfast;
    if (has('lunch|midday|afternoon')) return MealContext.lunch;
    if (has('dinner|tonight|supper|evening')) return MealContext.dinner;
    return MealContext.general;
  }

  int? _extractTime(String q) {
    final hrMatch = RegExp(r'(\d+)\s*h').firstMatch(q);
    final minMatch = RegExp(r'(\d+)\s*m').firstMatch(q);
    int total = 0;
    if (hrMatch != null) total += int.parse(hrMatch.group(1)!) * 60;
    if (minMatch != null) total += int.parse(minMatch.group(1)!);
    return total > 0 ? total : null;
  }

  String? _extractIngredient(String q) {
    final m = RegExp(
        r'\b(?:with|use up|using|got)\s+([a-zA-Z]+)\b',
        caseSensitive: false).firstMatch(q);
    return m?.group(1);
  }

  bool _extractUntried(String q) =>
      RegExp(r'\b(untried|never made|new|test|backlog)\b',
          caseSensitive: false).hasMatch(q);

  ({String? cuisine, String? course, int matchCount}) _scanTaxonomy(
      String q, String? excludeCuisine) {
    String? firstCuisine;
    String? firstCourse;
    int matchCount = 0;

    for (final c in Cuisine.all) {
      if (cuisineMatchesTerm(c.name, excludeCuisine)) continue;
      if (_matchesBoundary(q, c.name.toLowerCase())) {
        firstCuisine ??= c.name;
        matchCount++;
      }
    }

    for (final c in Course.defaults) {
      final nameMatches = _matchesBoundary(q, c.name.toLowerCase());
      final slugMatches = _matchesBoundary(q, c.slug.toLowerCase());
      if (nameMatches || slugMatches) {
        firstCourse ??= c.slug;
        matchCount++;
      }
    }

    return (cuisine: firstCuisine, course: firstCourse, matchCount: matchCount);
  }

  bool _matchesBoundary(String text, String term) {
    if (term.isEmpty) return false;
    return RegExp(r'\b' + RegExp.escape(term) + r'\b').hasMatch(text);
  }

  static String _toTitleCase(String s) => s
      .split(' ')
      .map((w) => w.isEmpty ? '' : '${w[0].toUpperCase()}${w.substring(1)}')
      .join(' ');

  List<String> _extractPreferredCourses(String q) {
    final courses = <String>{};
    if (_matchesBoundary(q, 'light') || _matchesBoundary(q, 'fresh') || _matchesBoundary(q, 'simple')) {
      courses.addAll(['soup', 'salad', 'sides']);
    }
    if (_matchesBoundary(q, 'cozy') || _matchesBoundary(q, 'comfort') ||
        _matchesBoundary(q, 'warm') || _matchesBoundary(q, 'hearty') ||
        _matchesBoundary(q, 'rainy') || _matchesBoundary(q, 'raining')) {
      courses.addAll(['mains', 'soup']);
    }
    if (_matchesBoundary(q, 'heavy') || _matchesBoundary(q, 'rich') || _matchesBoundary(q, 'indulgent')) {
      courses.addAll(['mains', 'desserts', 'smoking']);
    }
    return courses.toList();
  }

  bool _extractPrefersLongProject(String q) =>
      q.contains('long weekend') ||
      _matchesBoundary(q, 'project') ||
      q.contains('i have time') ||
      q.contains('day off') ||
      q.contains('taking my time');

  bool _extractPrefersSlowCooked(String q) =>
      RegExp(r'\b(cozy|comfort|warm|rainy|raining)\b').hasMatch(q);

  /// Recency signal: "what haven't I had in a while", "haven't made in a
  /// while", "forgotten". Deliberately not part of [_extractUntried].
  bool _extractWantsForgotten(String q) =>
      RegExp(r'\bforgotten\b').hasMatch(q) ||
      RegExp(r'\bforgot about\b').hasMatch(q) ||
      RegExp(
        r"\bhaven['’]?t\s+[^.?!,;]*?\b(?:in a while|in ages|for a while|lately|in some time)\b",
      ).hasMatch(q);

  static final RegExp _aversionPattern = RegExp(
    r"\b(?:sick of|tired of|avoid|no|don['’]?t feel like|do not feel like)\s+([a-z]+(?:\s+[a-z]+)?)",
    caseSensitive: false,
  );

  /// Extracts a cuisine (or cuisine region) to exclude. Only terms that
  /// resolve to a known cuisine or region count, so "no dairy" excludes
  /// nothing.
  String? _extractExcludeCuisine(String q) {
    for (final m in _aversionPattern.allMatches(q)) {
      final words = m.group(1)!.trim().toLowerCase().split(RegExp(r'\s+'));
      final candidates = [
        if (words.length > 1) words.join(' '),
        words.first,
      ];
      for (final candidate in candidates) {
        if (_isKnownCuisineTerm(candidate)) return candidate;
      }
    }
    return null;
  }

  bool _isKnownCuisineTerm(String term) =>
      Cuisine.byName(term) != null ||
      ContinentMapping.cuisineToCountry.containsKey(term) ||
      ContinentMapping.cuisineToContinent.containsKey(term) ||
      Cuisine.continents.any((c) => c.toLowerCase() == term) ||
      ContinentMapping.allContinents
          .any((c) => c != 'All' && c.toLowerCase() == term);
}
