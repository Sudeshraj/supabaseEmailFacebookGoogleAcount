import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_application_1/theme/app_theme.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../extensions/context_extensions.dart';
import '../../services/timezone_service.dart';

/// Customer "Search & Filter": find a business by name, service, category,
/// business type, city or rating. Opens the business profile on tap; the
/// filters stay as they were when the customer comes back.
class SalonSearchScreen extends StatefulWidget {
  const SalonSearchScreen({
    super.key,
    required this.userTimezone,
    this.initialQuery = '',
  });

  final String userTimezone;
  final String initialQuery;

  @override
  State<SalonSearchScreen> createState() => _SalonSearchScreenState();
}

/// Everything chosen in the filter sheet (plus the category chips).
class _Filters {
  int? groupId;
  int? typeId;
  String? category;
  String? city;
  double? minRating;

  _Filters copy() => _Filters()
    ..groupId = groupId
    ..typeId = typeId
    ..category = category
    ..city = city
    ..minRating = minRating;

  int get sheetCount =>
      [typeId, category, city, minRating].where((v) => v != null).length;

  bool get isEmpty => groupId == null && sheetCount == 0;
}

const Map<String, String> _sortLabels = {
  'rating': 'Top rated',
  'popular': 'Most popular',
  'name': 'Name A-Z',
};

Future<Map<String, dynamic>> _fetchOptions(int? groupId, int? typeId) async {
  final data = await Supabase.instance.client.rpc(
    'get_salon_filter_options',
    params: {'p_business_category_id': groupId, 'p_business_type_id': typeId},
  );
  return Map<String, dynamic>.from(data as Map);
}

List<Map<String, dynamic>> _maps(Object? value) => [
  for (final e in (value as List? ?? const []))
    Map<String, dynamic>.from(e as Map),
];

List<String> _strings(Object? value) => [
  for (final e in (value as List? ?? const [])) e.toString(),
];

class _SalonSearchScreenState extends State<SalonSearchScreen> {
  static const int _pageSize = 20;

  final _supabase = Supabase.instance.client;
  late final TextEditingController _search;
  final _scroll = ScrollController();
  Timer? _debounce;

  _Filters _filters = _Filters();
  String _sort = 'rating';

  Map<String, dynamic> _options = {};
  List<Map<String, dynamic>> _salons = [];
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = false;
  bool _failed = false;
  int _seq = 0; // ignores answers of older searches

  @override
  void initState() {
    super.initState();
    _search = TextEditingController(text: widget.initialQuery);
    _scroll.addListener(_onScroll);
    _loadOptions();
    _runSearch();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadOptions() async {
    try {
      // the chips at the top always show every business category
      final options = await _fetchOptions(null, null);
      if (mounted) setState(() => _options = options);
    } catch (e) {
      debugPrint('❌ Filter options error: $e');
    }
  }

  Future<List<Map<String, dynamic>>> _fetchPage(int offset) async {
    final rows = await _supabase.rpc(
      'search_salons',
      params: {
        'p_search': _search.text.trim(),
        'p_business_category_id': _filters.groupId,
        'p_business_type_id': _filters.typeId,
        'p_category': _filters.category,
        'p_city': _filters.city,
        'p_min_rating': _filters.minRating,
        'p_sort': _sort,
        'p_limit': _pageSize,
        'p_offset': offset,
      },
    );
    return _maps(rows);
  }

  /// [silent] keeps the current list on screen while it is refreshed.
  Future<void> _runSearch({bool silent = false}) async {
    final seq = ++_seq;
    if (!silent) {
      setState(() {
        _loading = true;
        _failed = false;
      });
    }
    try {
      final rows = await _fetchPage(0);
      if (!mounted || seq != _seq) return;
      setState(() {
        _salons = rows;
        _hasMore = rows.length == _pageSize;
        _loading = false;
        _loadingMore = false;
        _failed = false;
      });
      if (!silent && _scroll.hasClients) _scroll.jumpTo(0);
    } catch (e) {
      debugPrint('❌ Business search error: $e');
      if (!mounted || seq != _seq) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        _failed = true;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || !_hasMore) return;
    final seq = _seq;
    setState(() => _loadingMore = true);
    try {
      final rows = await _fetchPage(_salons.length);
      if (!mounted || seq != _seq) return;
      setState(() {
        _salons = [..._salons, ...rows];
        _hasMore = rows.length == _pageSize;
        _loadingMore = false;
      });
    } catch (e) {
      debugPrint('❌ Load more error: $e');
      if (!mounted || seq != _seq) return;
      setState(() {
        _loadingMore = false;
        _hasMore = false; // pull to refresh to try again
      });
    }
  }

  void _onScroll() {
    if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 300) {
      _loadMore();
    }
  }

  void _onQueryChanged(String _) {
    setState(() {}); // clear button
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), _runSearch);
  }

  void _apply(VoidCallback change) {
    _debounce?.cancel();
    setState(change);
    _runSearch();
  }

  void _clearAll() {
    _search.clear();
    _apply(() => _filters = _Filters());
  }

  Future<void> _openFilters() async {
    FocusScope.of(context).unfocus();
    final result = await showModalBottomSheet<_Filters>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: context.backgroundColor,
      constraints: const BoxConstraints(maxWidth: 640),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => _FilterSheet(initial: _filters.copy()),
    );
    if (result != null && mounted) _apply(() => _filters = result);
  }

  Future<void> _openSalon(Map<String, dynamic> salon) async {
    FocusScope.of(context).unfocus();
    await context.push('/customer/salon-profile', extra: salon);
    // the customer may have blocked or reviewed the business there
    if (mounted) _runSearch(silent: true);
  }

  // ==================== UI ====================
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.backgroundColor,
      appBar: AppBar(title: const Text('Find a business')),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: Column(
              children: [
                _buildSearchField(),
                _buildGroupChips(),
                _buildToolbar(),
                _buildActiveFilters(),
                Expanded(child: _buildResults()),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSearchField() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: TextField(
        controller: _search,
        textInputAction: TextInputAction.search,
        style: TextStyle(color: context.textColor),
        onChanged: _onQueryChanged,
        onSubmitted: (_) {
          _debounce?.cancel();
          _runSearch();
        },
        decoration: InputDecoration(
          hintText: 'Business, service, category or area',
          hintStyle: TextStyle(color: context.secondaryTextColor),
          prefixIcon: Icon(Icons.search, color: context.secondaryTextColor),
          suffixIcon: _search.text.isEmpty
              ? null
              : IconButton(
                  tooltip: 'Clear search',
                  icon: Icon(Icons.close, color: context.secondaryTextColor),
                  onPressed: () {
                    _search.clear();
                    _apply(() {});
                  },
                ),
          filled: true,
          fillColor: context.cardColor,
          contentPadding: const EdgeInsets.symmetric(vertical: 12),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(30),
            borderSide: BorderSide(color: context.dividerColor),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(30),
            borderSide: const BorderSide(color: AppTheme.primary),
          ),
        ),
      ),
    );
  }

  Widget _buildGroupChips() {
    final groups = _maps(_options['business_categories']);
    if (groups.isEmpty) return const SizedBox.shrink();

    Widget chip(String label, int? id) => Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text(label),
        selected: _filters.groupId == id,
        selectedColor: AppTheme.primary.withValues(alpha: 0.2),
        onSelected: (_) {
          if (_filters.groupId == id) return;
          // type and service category belong to the old business category
          _apply(() {
            _filters
              ..groupId = id
              ..typeId = null
              ..category = null;
          });
        },
      ),
    );

    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        children: [
          chip('All', null),
          for (final g in groups) chip(g['name'].toString(), g['id'] as int),
        ],
      ),
    );
  }

  Widget _buildToolbar() {
    final count = _filters.sheetCount;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
      child: Row(
        children: [
          OutlinedButton.icon(
            onPressed: _openFilters,
            icon: const Icon(Icons.tune, size: 18),
            label: Text(count == 0 ? 'Filters' : 'Filters ($count)'),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppTheme.primary,
              side: const BorderSide(color: AppTheme.primary),
            ),
          ),
          const Spacer(),
          PopupMenuButton<String>(
            tooltip: 'Sort',
            initialValue: _sort,
            onSelected: (v) => _apply(() => _sort = v),
            itemBuilder: (_) => [
              for (final s in _sortLabels.entries)
                PopupMenuItem(value: s.key, child: Text(s.value)),
            ],
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  Icon(Icons.sort, size: 18, color: context.secondaryTextColor),
                  const SizedBox(width: 4),
                  Text(
                    _sortLabels[_sort]!,
                    style: TextStyle(color: context.textColor),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActiveFilters() {
    if (_filters.isEmpty) return const SizedBox.shrink();

    Widget chip(String label, VoidCallback onRemove) =>
        InputChip(label: Text(label), onDeleted: () => _apply(onRemove));

    String? typeName;
    for (final t in _maps(_options['business_types'])) {
      if (t['id'] == _filters.typeId) typeName = t['name']?.toString();
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (_filters.typeId != null)
              chip(typeName ?? 'Business type', () => _filters.typeId = null),
            if (_filters.category != null)
              chip(_filters.category!, () => _filters.category = null),
            if (_filters.city != null)
              chip(_filters.city!, () => _filters.city = null),
            if (_filters.minRating != null)
              chip('★ ${_filters.minRating}+', () => _filters.minRating = null),
            TextButton(onPressed: _clearAll, child: const Text('Clear all')),
          ],
        ),
      ),
    );
  }

  Widget _buildResults() {
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(color: AppTheme.primary),
      );
    }
    if (_failed) {
      return _buildMessage(
        Icons.cloud_off,
        'Could not load businesses',
        'Check your connection and try again.',
        'Retry',
        _runSearch,
      );
    }
    if (_salons.isEmpty) {
      final nothingChosen = _filters.isEmpty && _search.text.trim().isEmpty;
      return _buildMessage(
        Icons.search_off,
        'No businesses found',
        nothingChosen
            ? 'There are no businesses to show yet.'
            : 'Try another word or remove some filters.',
        nothingChosen ? null : 'Clear all',
        _clearAll,
      );
    }
    return RefreshIndicator(
      color: AppTheme.primary,
      onRefresh: () => _runSearch(silent: true),
      child: ListView.builder(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        itemCount: _salons.length + (_hasMore ? 1 : 0),
        itemBuilder: (context, index) {
          if (index < _salons.length) return _buildSalonCard(_salons[index]);
          // on a tall screen the first page may not scroll at all
          return Center(
            child: _loadingMore
                ? const Padding(
                    padding: EdgeInsets.all(12),
                    child: CircularProgressIndicator(color: AppTheme.primary),
                  )
                : TextButton(
                    onPressed: _loadMore,
                    child: const Text('Show more'),
                  ),
          );
        },
      ),
    );
  }

  Widget _buildMessage(
    IconData icon,
    String title,
    String text,
    String? action,
    VoidCallback onAction,
  ) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            Icon(icon, size: 56, color: context.secondaryTextColor),
            const SizedBox(height: 12),
            Text(
              title,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: context.textColor,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(color: context.secondaryTextColor),
            ),
            if (action != null) ...[
              const SizedBox(height: 12),
              OutlinedButton(onPressed: onAction, child: Text(action)),
            ],
          ],
        ),
      ),
    );
  }

  String _localTime(Object? utcTime) {
    final time = utcTime?.toString() ?? '';
    if (time.length < 5) return '--:--';
    try {
      return TimezoneService.utcToLocalTimeForDateWithTimezone(
        time.substring(0, 5),
        DateTime(2024, 1, 1),
        widget.userTimezone,
      );
    } catch (_) {
      return time.substring(0, 5);
    }
  }

  Widget _buildSalonCard(Map<String, dynamic> salon) {
    final name = salon['name']?.toString() ?? 'Business';
    final logo = salon['logo_url']?.toString() ?? '';
    final reviews = (salon['review_count'] as num?)?.toInt() ?? 0;
    final rating = (salon['avg_rating'] as num?)?.toDouble() ?? 0;
    final type = salon['business_type']?.toString() ?? '';
    final services = _strings(salon['matched_services']);
    final place = [salon['address'], salon['city']]
        .map((v) => v?.toString().trim() ?? '')
        .where((v) => v.isNotEmpty)
        .toSet()
        .join(', ');
    final secondary = TextStyle(
      fontSize: 13,
      color: context.secondaryTextColor,
    );

    final letter = Center(
      child: Text(
        name.isEmpty ? 'B' : name.characters.first.toUpperCase(),
        style: const TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.bold,
          color: AppTheme.primary,
        ),
      ),
    );

    return Card(
      color: context.cardColor,
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: context.dividerColor),
      ),
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openSalon(salon),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  width: 64,
                  height: 64,
                  color: AppTheme.primary.withValues(alpha: 0.12),
                  child: logo.isEmpty
                      ? letter
                      : Image.network(
                          logo,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => letter,
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: context.textColor,
                      ),
                    ),
                    if (type.isNotEmpty)
                      Text(
                        type,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: secondary,
                      ),
                    if (place.isNotEmpty)
                      Text(
                        place,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: secondary,
                      ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 12,
                      children: [
                        Text(
                          reviews == 0
                              ? '☆ No reviews yet'
                              : '★ ${rating.toStringAsFixed(1)} ($reviews)',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: reviews == 0
                                ? context.secondaryTextColor
                                : Colors.amber.shade700,
                          ),
                        ),
                        Text(
                          '${_localTime(salon['open_time'])} - '
                          '${_localTime(salon['close_time'])}',
                          style: secondary,
                        ),
                      ],
                    ),
                    if (services.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final s in services)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: AppTheme.primary.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                s,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: context.textColor,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              Icon(Icons.chevron_right, color: context.secondaryTextColor),
            ],
          ),
        ),
      ),
    );
  }
}

// ============================================================
// FILTER BOTTOM SHEET
// ============================================================
class _FilterSheet extends StatefulWidget {
  const _FilterSheet({required this.initial});

  final _Filters initial;

  @override
  State<_FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends State<_FilterSheet> {
  late _Filters _filters;
  Map<String, dynamic>? _options;
  bool _failed = false;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _filters = widget.initial;
    _load();
  }

  /// Service categories and cities follow the chosen business type.
  Future<void> _load() async {
    final seq = ++_seq;
    try {
      final options = await _fetchOptions(_filters.groupId, _filters.typeId);
      if (!mounted || seq != _seq) return;
      final categories = _strings(options['service_categories']);
      final cities = _strings(options['cities']);
      setState(() {
        _options = options;
        _failed = false;
        // drop choices that no longer exist for this business type
        if (!categories.contains(_filters.category)) _filters.category = null;
        if (!cities.contains(_filters.city)) _filters.city = null;
      });
    } catch (e) {
      debugPrint('❌ Filter options error: $e');
      if (mounted && seq == _seq) setState(() => _failed = true);
    }
  }

  Widget _section<T>(
    String title,
    List<(T, String)> items,
    T? selected,
    ValueChanged<T?> onChanged,
  ) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontWeight: FontWeight.w600,
              color: context.textColor,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (value, label) in items)
                FilterChip(
                  label: Text(label),
                  selected: selected == value,
                  selectedColor: AppTheme.primary.withValues(alpha: 0.2),
                  onSelected: (on) => onChanged(on ? value : null),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSections() {
    final options = _options;
    if (options == null) {
      return Padding(
        padding: const EdgeInsets.all(32),
        child: Center(
          child: _failed
              ? TextButton(onPressed: _load, child: const Text('Retry'))
              : const CircularProgressIndicator(color: AppTheme.primary),
        ),
      );
    }

    final types = _maps(options['business_types'])
        .where(
          (t) =>
              _filters.groupId == null || t['category_id'] == _filters.groupId,
        )
        .toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _section<int>(
          'Business type',
          [for (final t in types) (t['id'] as int, t['name'].toString())],
          _filters.typeId,
          (v) {
            setState(() => _filters.typeId = v);
            _load();
          },
        ),
        _section<String>(
          'Service category',
          [for (final c in _strings(options['service_categories'])) (c, c)],
          _filters.category,
          (v) => setState(() => _filters.category = v),
        ),
        _section<String>(
          'City',
          [for (final c in _strings(options['cities'])) (c, c)],
          _filters.city,
          (v) => setState(() => _filters.city = v),
        ),
        _section<double>(
          'Rating',
          const [(3.0, '★ 3+'), (4.0, '★ 4+'), (4.5, '★ 4.5+')],
          _filters.minRating,
          (v) => setState(() => _filters.minRating = v),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.85,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Filters',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: context.textColor,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () {
                    setState(() {
                      // the business category chips are outside the sheet
                      _filters = _Filters()..groupId = _filters.groupId;
                    });
                    _load();
                  },
                  child: const Text('Reset'),
                ),
                IconButton(
                  tooltip: 'Close',
                  icon: Icon(Icons.close, color: context.textColor),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: SizedBox(width: double.infinity, child: _buildSections()),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: () => Navigator.pop(context, _filters),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primary,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                child: const Text('Show results'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
