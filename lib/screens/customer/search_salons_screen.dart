// screens/customer/search_salons_screen.dart

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_application_1/theme/app_theme.dart';
import 'package:flutter_application_1/services/ad_service.dart';
import 'package:flutter_application_1/widgets/ad_banner.dart';
import 'package:flutter_application_1/extensions/context_extensions.dart';
import 'package:flutter_application_1/widgets/review_safety.dart';
import 'package:flutter_application_1/screens/authantication/command/blocked_list_screen.dart';

class SearchSalonsScreen extends StatefulWidget {
  const SearchSalonsScreen({super.key});

  @override
  State<SearchSalonsScreen> createState() => _SearchSalonsScreenState();
}

class _SearchSalonsScreenState extends State<SearchSalonsScreen> {
  final supabase = Supabase.instance.client;

  // ✅ SharedPreferences key for recent searches
  static const String _kRecentSearchesKey = 'recent_salon_searches';
  static const int _kMaxRecentSearches = 10;

  // Search state
  String _searchQuery = '';
  bool _isLoading = false;
  bool _isSearching = false; // true = showing the search results
  bool _searchError = false;

  // Results
  List<Map<String, dynamic>> _searchResults = [];
  List<Map<String, dynamic>> _suggestions = [];
  List<Map<String, dynamic>> _recentSalons = [];

  // Recent searches
  List<String> _recentSearches = [];

  // Businesses this customer blocked
  Set<int> _blockedSalonIds = {};

  List<Map<String, dynamic>> _withoutBlocked(List<dynamic> salons) =>
      List<Map<String, dynamic>>.from(
        salons,
      ).where((s) => !_blockedSalonIds.contains(s['id'])).toList();

  /// after coming back from a profile / blocked list
  Future<void> _refreshBlocked() async {
    Set<int> ids;
    try {
      ids = await loadBlockedSalonIds();
    } catch (e) {
      debugPrint('⚠️ Could not refresh the blocked list: $e');
      return;
    }
    if (!mounted) return;
    final unblocked = _blockedSalonIds.difference(ids).isNotEmpty;
    _blockedSalonIds = ids;
    setState(() {
      _searchResults = _withoutBlocked(_searchResults);
      _suggestions = _withoutBlocked(_suggestions);
      _recentSalons = _withoutBlocked(_recentSalons);
    });
    if (unblocked) {
      await _loadRecentSalons();
      if (_searchQuery.trim().isNotEmpty) await _searchSalons(_searchQuery);
    }
  }

  // Controllers
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();

  // Web Scroll Controller
  final ScrollController _scrollController = ScrollController();
  // Separate controller for the suggestions list (web) so the two scrollables
  // never share one controller.
  final ScrollController _suggestionsScrollController = ScrollController();

  // Debounce timer
  Timer? _debounceTimer;
  Timer? _suggestionTimer;

  // ✅ Race condition protection — latest request ID
  int _searchRequestId = 0;
  int _suggestionRequestId = 0;

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  Future<void> _initialize() async {
    await _loadRecentSearches();
    try {
      _blockedSalonIds = await loadBlockedSalonIds();
    } catch (e) {
      debugPrint('⚠️ Could not load the blocked list: $e');
    }
    if (!mounted) return;
    await _loadRecentSalons();
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocusNode.dispose();
    _scrollController.dispose();
    _suggestionsScrollController.dispose();
    _debounceTimer?.cancel();
    _suggestionTimer?.cancel();
    super.dispose();
  }

  // ============================================================
  // ✅ LOAD RECENT SEARCHES (from SharedPreferences)
  // ============================================================
  Future<void> _loadRecentSearches() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(_kRecentSearchesKey) ?? [];

      if (!mounted) return;
      setState(() {
        _recentSearches = saved;
      });

      debugPrint('✅ Loaded ${saved.length} recent searches');
    } catch (e) {
      debugPrint('❌ Error loading recent searches: $e');
    }
  }

  // ============================================================
  // ✅ SAVE RECENT SEARCHES (to SharedPreferences)
  // ============================================================
  Future<void> _saveRecentSearches() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_kRecentSearchesKey, _recentSearches);
    } catch (e) {
      debugPrint('❌ Error saving recent searches: $e');
    }
  }

  // ============================================================
  // ✅ LOAD RECENT SALONS (For suggestions)
  // ============================================================
  Future<void> _loadRecentSalons() async {
    try {
      final response = await supabase
          .from('salons')
          .select('id, name, logo_url, address')
          .eq('is_active', true)
          .eq('review_status', 'approved')
          .order('created_at', ascending: false)
          .limit(10);

      if (!mounted) return;
      setState(() {
        _recentSalons = _withoutBlocked(response);
        _suggestions = _withoutBlocked(response);
      });
    } catch (e) {
      debugPrint('❌ Error loading recent salons: $e');
    }
  }

  // ============================================================
  // ✅ SEARCH SALONS
  //  - Race condition protection via request ID
  //  - Mounted checks after every await
  //  - Single query for follower counts (no N+1)
  // ============================================================
  Future<void> _searchSalons(String query, {bool addToRecent = false}) async {
    final trimmedQuery = query.trim();

    // ✅ every call (also an empty one) makes older answers stale
    final requestId = ++_searchRequestId;

    if (trimmedQuery.isEmpty) {
      if (!mounted) return;
      setState(() {
        _searchResults = [];
        _isSearching = false;
        _isLoading = false;
        _searchError = false;
      });
      return;
    }

    if (!mounted) return;
    setState(() {
      _isSearching = true;
      _isLoading = true;
      _searchError = false;
    });

    // % and _ typed by the customer must not act as wildcards
    final escaped = trimmedQuery
        .replaceAll('\\', '\\\\')
        .replaceAll('%', '\\%')
        .replaceAll('_', '\\_');

    try {
      final response = await supabase
          .from('salons')
          .select('''
            id,
            name,
            address,
            logo_url,
            cover_url,
            open_time,
            close_time,
            phone,
            email,
            description,
            currency_code,
            currency_symbol,
            created_at
          ''')
          .eq('is_active', true)
          .eq('review_status', 'approved')
          .ilike('name', '%$escaped%')
          .order('name')
          .limit(20);

      // ✅ Check if this is still the latest request
      if (!mounted || requestId != _searchRequestId) {
        debugPrint('⚠️ Stale search response ignored');
        return;
      }

      final results = _withoutBlocked(response);

      // ✅ Single query for follower counts of all matched salons
      if (results.isNotEmpty) {
        final salonIds = results.map((s) => s['id']).toList();

        final followerRows = await supabase
            .from('salon_followers')
            .select('salon_id')
            .inFilter('salon_id', salonIds);

        // ✅ Check if still latest
        if (!mounted || requestId != _searchRequestId) return;

        // Build a count map
        final Map<int, int> followerCounts = {};
        for (final row in followerRows) {
          final sid = (row['salon_id'] as num?)?.toInt();
          if (sid == null) continue;
          followerCounts[sid] = (followerCounts[sid] ?? 0) + 1;
        }

        for (var salon in results) {
          final sid = (salon['id'] as num?)?.toInt();
          salon['follower_count'] = sid != null
              ? (followerCounts[sid] ?? 0)
              : 0;
        }
      }

      if (!mounted || requestId != _searchRequestId) return;

      setState(() {
        _searchResults = results;
        _isLoading = false;
        _isSearching = true; // show the results
        _searchError = false;
      });

      // ✅ Only add to recent when explicitly requested
      if (addToRecent && results.isNotEmpty) {
        await _addRecentSearch(trimmedQuery);
      }
    } catch (e) {
      debugPrint('❌ Error searching salons: $e');

      if (!mounted || requestId != _searchRequestId) return;

      setState(() {
        _isLoading = false;
        _isSearching = true;
        _searchError = true;
        _searchResults = [];
      });
    }
  }

  // ============================================================
  // ✅ ADD RECENT SEARCH (persisted to SharedPreferences)
  // ============================================================
  Future<void> _addRecentSearch(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;

    if (!mounted) return;
    setState(() {
      _recentSearches.remove(trimmed);
      _recentSearches.insert(0, trimmed);
      if (_recentSearches.length > _kMaxRecentSearches) {
        _recentSearches = _recentSearches.sublist(0, _kMaxRecentSearches);
      }
    });

    await _saveRecentSearches();
  }

  // ============================================================
  // ✅ CLEAR RECENT SEARCHES
  // ============================================================
  Future<void> _clearRecentSearches() async {
    if (!mounted) return;
    setState(() {
      _recentSearches.clear();
    });

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_kRecentSearchesKey);
    } catch (e) {
      debugPrint('❌ Error clearing recent searches: $e');
    }
  }

  // ============================================================
  // ✅ GET SUGGESTIONS (race-safe)
  // ============================================================
  Future<void> _getSuggestions(String query) async {
    final trimmedQuery = query.trim();

    if (trimmedQuery.isEmpty) {
      _suggestionRequestId++;
      if (!mounted) return;
      setState(() {
        _suggestions = _recentSalons;
      });
      return;
    }

    final requestId = ++_suggestionRequestId;
    final escaped = trimmedQuery
        .replaceAll('\\', '\\\\')
        .replaceAll('%', '\\%')
        .replaceAll('_', '\\_');

    try {
      final response = await supabase
          .from('salons')
          .select('id, name, logo_url, address')
          .eq('is_active', true)
          .eq('review_status', 'approved')
          .ilike('name', '%$escaped%')
          .order('name')
          .limit(5);

      if (!mounted || requestId != _suggestionRequestId) return;

      setState(() {
        _suggestions = _withoutBlocked(response);
      });
    } catch (e) {
      debugPrint('❌ Error getting suggestions: $e');
    }
  }

  // ============================================================
  // NAVIGATION
  // ============================================================
  Future<void> _navigateToSalonProfile(Map<String, dynamic> salon) async {
    await context.push('/customer/salon-profile', extra: salon);
    await _refreshBlocked();
  }

  void _navigateToBooking(Map<String, dynamic> salon) {
    context.push('/customer/booking-flow', extra: salon);
  }

  // ============================================================
  // ✅ CLEAR SEARCH
  // ============================================================
  void _clearSearch() {
    if (!mounted) return;
    // a pending / running search must not come back after clearing
    _debounceTimer?.cancel();
    _suggestionTimer?.cancel();
    _searchRequestId++;
    _suggestionRequestId++;
    setState(() {
      _searchError = false;
      _searchQuery = '';
      _searchController.clear();
      _searchResults = [];
      _isSearching = false;
      _isLoading = false;
      // ✅ Reset suggestions to recent salons
      _suggestions = _recentSalons;
    });
    _searchFocusNode.unfocus();
  }

  // ============================================================
  // ✅ ON SEARCH CHANGED (debounced, race-safe)
  // ============================================================
  void _onSearchChanged(String value) {
    if (!mounted) return;
    // typing: back to the suggestions, an older search answer is dropped
    _searchRequestId++;
    setState(() {
      _searchQuery = value;
      _isSearching = false;
      _isLoading = false;
      _searchError = false;
    });

    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 500), () {
      if (!mounted) return;
      _searchSalons(value);
    });

    _suggestionTimer?.cancel();
    if (value.trim().isNotEmpty) {
      _suggestionTimer = Timer(const Duration(milliseconds: 250), () {
        if (mounted) _getSuggestions(value);
      });
    } else {
      _suggestionRequestId++;
      setState(() {
        _suggestions = _recentSalons;
      });
    }
  }

  // ============================================================
  // ✅ ON SEARCH SUBMITTED (persist recent + search immediately)
  // ============================================================
  void _onSearchSubmitted(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return;

    _debounceTimer?.cancel();
    _suggestionTimer?.cancel();
    _searchSalons(trimmed, addToRecent: true);
    _searchFocusNode.unfocus();
  }

  // ============================================================
  // ✅ ON SUGGESTION TAP (persist recent)
  // ============================================================
  void _onSuggestionTap(Map<String, dynamic> salon) {
    final name = salon['name']?.toString() ?? '';
    if (name.isNotEmpty) {
      _addRecentSearch(name);
    }
    _navigateToSalonProfile(salon);
  }

  // ============================================================
  // ✅ ON RECENT SEARCH TAP
  // ============================================================
  void _onRecentSearchTap(String query) {
    if (!mounted) return;
    _debounceTimer?.cancel();
    _suggestionTimer?.cancel();
    setState(() {
      _searchQuery = query;
      _searchController.text = query;
    });
    _searchSalons(query, addToRecent: true);
    _searchFocusNode.unfocus();
  }

  // ============================================================
  // BUILD METHODS
  // ============================================================

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDarkMode;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isWeb = screenWidth > 800;

    return Scaffold(
      backgroundColor: isDark
          ? const Color(0xFF121212)
          : const Color(0xFFF8F9FA),
      appBar: AppBar(
        title: const Text(
          'Find Businesses',
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.bold,
            color: Colors.white,
          ),
        ),
        backgroundColor: AppTheme.primary,
        foregroundColor: Colors.white,
        elevation: 0,
        centerTitle: isWeb,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios, color: Colors.white),
          onPressed: () => Navigator.pop(context),
        ),
        actions: [
          IconButton(
            tooltip: 'Blocked list',
            icon: const Icon(Icons.block, color: Colors.white),
            onPressed: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const BlockedListScreen()),
              );
              await _refreshBlocked();
            },
          ),
        ],
      ),
      body: SafeArea(child: isWeb ? _buildWebLayout() : _buildMobileLayout()),
      bottomNavigationBar: const AdBanner(audience: AdAudience.customer),
    );
  }

  // ✅ WEB LAYOUT
  Widget _buildWebLayout() {
    final isDark = context.isDarkMode;

    // The white "card" (1200px max width) is drawn as a background layer.
    // The scrollable content on top spans the FULL screen width, so the
    // scrollbar sits at the far-right edge of the screen. The 1200px
    // centering is applied with horizontal padding (`side`), so everything
    // looks the same as before.
    return LayoutBuilder(
      builder: (context, constraints) {
        final double side = ((constraints.maxWidth - 1200) / 2).clamp(
          0.0,
          double.infinity,
        );

        return Column(
          children: [
            Center(
              child: Container(
                constraints: const BoxConstraints(maxWidth: 1200),
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                child: _buildSearchBar(),
              ),
            ),
            const SizedBox(height: 16),
            Expanded(
              child: Stack(
                children: [
                  // Background card
                  Positioned.fill(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(side + 16, 0, side + 16, 16),
                      child: Container(
                        decoration: BoxDecoration(
                          color: isDark
                              ? const Color(0xFF121212)
                              : Colors.white,
                          borderRadius: BorderRadius.circular(16),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(
                                alpha: isDark ? 0.3 : 0.05,
                              ),
                              blurRadius: 20,
                              offset: const Offset(0, 4),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                  // Content (full width)
                  Positioned.fill(
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: _isSearching
                          ? _buildSearchResults(side: side)
                          : _buildSuggestions(side: side),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  // ✅ MOBILE LAYOUT
  Widget _buildMobileLayout() {
    return Column(
      children: [
        _buildSearchBar(),
        Expanded(
          child: _isSearching ? _buildSearchResults() : _buildSuggestions(),
        ),
      ],
    );
  }

  // ✅ SEARCH BAR
  Widget _buildSearchBar() {
    final isDark = context.isDarkMode;
    final isWeb = MediaQuery.sizeOf(context).width > 800;

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: isWeb ? 16 : 12,
        vertical: isWeb ? 16 : 8,
      ),
      color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF2A2A2A) : Colors.grey[50],
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: _searchFocusNode.hasFocus
                ? AppTheme.primary
                : (isDark ? Colors.grey[700]! : Colors.grey[300]!),
            width: _searchFocusNode.hasFocus ? 2 : 1,
          ),
        ),
        child: Row(
          children: [
            Icon(
              Icons.search,
              color: isDark ? Colors.white70 : Colors.grey[500],
              size: 24,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _searchController,
                focusNode: _searchFocusNode,
                onChanged: _onSearchChanged,
                onSubmitted: _onSearchSubmitted,
                textInputAction: TextInputAction.search,
                style: TextStyle(
                  color: isDark ? Colors.white : Colors.black87,
                  fontSize: isWeb ? 16 : 14,
                ),
                decoration: InputDecoration(
                  hintText: 'Search for businesses...',
                  hintStyle: TextStyle(
                    color: isDark ? Colors.white70 : Colors.grey[400],
                    fontSize: isWeb ? 15 : 13,
                  ),
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 12),
                ),
              ),
            ),
            if (_searchQuery.isNotEmpty)
              IconButton(
                icon: Icon(
                  Icons.close,
                  color: isDark ? Colors.white70 : Colors.grey[500],
                  size: 20,
                ),
                onPressed: _clearSearch,
                splashRadius: 20,
              ),
            if (_isLoading)
              const Padding(
                padding: EdgeInsets.only(right: 12),
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: AppTheme.primary,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ✅ SUGGESTIONS
  Widget _buildSuggestions({double side = 0}) {
    final isDark = context.isDarkMode;
    final isWeb = MediaQuery.sizeOf(context).width > 800;

    if (_searchQuery.isNotEmpty && _suggestions.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.search_off,
              size: 64,
              color: isDark ? Colors.white70 : Colors.grey[400],
            ),
            const SizedBox(height: 16),
            Text(
              'No businesses found',
              style: TextStyle(
                fontSize: 16,
                color: isDark ? Colors.white60 : Colors.grey[600],
              ),
            ),
          ],
        ),
      );
    }

    final list = ListView(
      controller: isWeb ? _suggestionsScrollController : null,
      padding: isWeb
          ? EdgeInsets.symmetric(horizontal: side + 32, vertical: 16)
          : const EdgeInsets.all(12),
      children: [
        if (_recentSearches.isNotEmpty && _searchQuery.isEmpty)
          _buildRecentSearches(),
        if (_suggestions.isNotEmpty) _buildSuggestionsList(),
      ],
    );

    if (!isWeb) return list;

    return Scrollbar(
      controller: _suggestionsScrollController,
      thumbVisibility: true,
      trackVisibility: true,
      thickness: 8.0,
      radius: const Radius.circular(10),
      scrollbarOrientation: ScrollbarOrientation.right,
      child: list,
    );
  }

  // ✅ RECENT SEARCHES
  Widget _buildRecentSearches() {
    final isDark = context.isDarkMode;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
          child: Row(
            children: [
              Text(
                'Recent Searches',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: isDark ? Colors.white : Colors.black87,
                ),
              ),
              const Spacer(),
              TextButton(
                onPressed: _clearRecentSearches,
                child: Text(
                  'Clear',
                  style: TextStyle(fontSize: 12, color: AppTheme.primary),
                ),
              ),
            ],
          ),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: _recentSearches.map((query) {
            return GestureDetector(
              onTap: () => _onRecentSearchTap(query),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: isDark ? const Color(0xFF2A2A2A) : Colors.grey[100],
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: isDark ? Colors.grey[700]! : Colors.grey[300]!,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.history,
                      size: 14,
                      color: isDark ? Colors.white70 : Colors.grey[500],
                    ),
                    const SizedBox(width: 4),
                    Text(
                      query,
                      style: TextStyle(
                        fontSize: 12,
                        color: isDark ? Colors.white70 : Colors.black87,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 16),
        const Divider(),
        const SizedBox(height: 8),
      ],
    );
  }

  // ✅ SUGGESTIONS LIST
  Widget _buildSuggestionsList() {
    final isDark = context.isDarkMode;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
          child: Text(
            _searchQuery.isNotEmpty ? 'Suggestions' : 'Recent Businesses',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: isDark ? Colors.white : Colors.black87,
            ),
          ),
        ),
        ..._suggestions.map((salon) => _buildSuggestionTile(salon)),
      ],
    );
  }

  // ✅ SUGGESTION TILE
  Widget _buildSuggestionTile(Map<String, dynamic> salon) {
    final isDark = context.isDarkMode;
    final name = salon['name']?.toString() ?? 'Business';
    final address = salon['address']?.toString() ?? '';
    final logoUrl = salon['logo_url']?.toString();

    // ✅ Safe initial
    final initial = name.isNotEmpty ? name[0].toUpperCase() : '?';

    return GestureDetector(
      onTap: () => _onSuggestionTap(salon),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        margin: const EdgeInsets.only(bottom: 4),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF2A2A2A) : Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isDark ? Colors.grey[700]! : Colors.grey[100]!,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 50,
              height: 50,
              decoration: BoxDecoration(
                color: AppTheme.primary.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(12),
                image: logoUrl != null && logoUrl.isNotEmpty
                    ? DecorationImage(
                        image: CachedNetworkImageProvider(logoUrl),
                        fit: BoxFit.cover,
                      )
                    : null,
              ),
              child: logoUrl == null || logoUrl.isEmpty
                  ? Center(
                      child: Text(
                        initial,
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          color: AppTheme.primary,
                        ),
                      ),
                    )
                  : null,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: isDark ? Colors.white : Colors.black87,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (address.isNotEmpty)
                    Text(
                      address,
                      style: TextStyle(
                        fontSize: 12,
                        color: isDark ? Colors.white60 : Colors.grey[600],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
            Icon(
              Icons.arrow_forward_ios,
              size: 14,
              color: isDark ? Colors.white30 : Colors.grey[400],
            ),
          ],
        ),
      ),
    );
  }

  // ✅ SEARCH RESULTS
  Widget _buildSearchResults({double side = 0}) {
    final isDark = context.isDarkMode;
    final isWeb = MediaQuery.sizeOf(context).width > 800;

    if (_isLoading) {
      return const Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CircularProgressIndicator(color: AppTheme.primary),
            SizedBox(height: 16),
            Text('Searching businesses...'),
          ],
        ),
      );
    }

    if (_searchError) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.cloud_off,
                size: 64,
                color: isDark ? Colors.white70 : Colors.grey[400],
              ),
              const SizedBox(height: 16),
              Text(
                'Could not search. Please check your connection and try again.',
                style: TextStyle(
                  fontSize: 16,
                  color: isDark ? Colors.white60 : Colors.grey[600],
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                onPressed: () => _searchSalons(_searchQuery),
                icon: const Icon(Icons.refresh),
                label: const Text('Retry'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primary,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (_searchResults.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.search_off,
                size: 64,
                color: isDark ? Colors.white70 : Colors.grey[400],
              ),
              const SizedBox(height: 16),
              Text(
                'No businesses found for "$_searchQuery"',
                style: TextStyle(
                  fontSize: 16,
                  color: isDark ? Colors.white60 : Colors.grey[600],
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                'Try adjusting your search',
                style: TextStyle(
                  fontSize: 14,
                  color: isDark ? Colors.white70 : Colors.grey[400],
                ),
              ),
            ],
          ),
        ),
      );
    }

    return isWeb
        ? Scrollbar(
            controller: _scrollController,
            thumbVisibility: true,
            trackVisibility: true,
            thickness: 8.0,
            radius: const Radius.circular(10),
            scrollbarOrientation: ScrollbarOrientation.right,
            child: GridView.builder(
              controller: _scrollController,
              padding: EdgeInsets.symmetric(horizontal: side + 24, vertical: 8),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 350,
                crossAxisSpacing: 16,
                mainAxisSpacing: 16,
                childAspectRatio: 0.85,
              ),
              itemCount: _searchResults.length,
              itemBuilder: (context, index) {
                final salon = _searchResults[index];
                return _buildSalonResultCard(salon);
              },
            ),
          )
        : ListView.builder(
            padding: const EdgeInsets.all(12),
            itemCount: _searchResults.length,
            itemBuilder: (context, index) {
              final salon = _searchResults[index];
              return _buildSalonResultCard(salon);
            },
          );
  }

  // ✅ SALON RESULT CARD
  Widget _buildSalonResultCard(Map<String, dynamic> salon) {
    final isDark = context.isDarkMode;
    final name = salon['name']?.toString() ?? 'Business';
    final address = salon['address']?.toString() ?? '';
    final logoUrl = salon['logo_url']?.toString();
    final coverUrl = salon['cover_url']?.toString();
    final description = salon['description']?.toString() ?? '';
    final followerCount = (salon['follower_count'] as num?)?.toInt() ?? 0;
    final isWeb = MediaQuery.sizeOf(context).width > 800;

    // ✅ Safe initials
    final singleInitial = name.isNotEmpty ? name[0].toUpperCase() : '?';
    final doubleInitial = name.length >= 2
        ? name.substring(0, 2).toUpperCase()
        : name.isNotEmpty
        ? name.toUpperCase()
        : '??';

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 3,
      color: isDark ? const Color(0xFF2A2A2A) : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: isDark
            ? BorderSide(color: Colors.grey[700]!, width: 0.5)
            : BorderSide.none,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Cover Image
          Container(
            height: isWeb ? 120 : 100,
            width: double.infinity,
            decoration: BoxDecoration(
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(16),
                topRight: Radius.circular(16),
              ),
              image: coverUrl != null && coverUrl.isNotEmpty
                  ? DecorationImage(
                      image: CachedNetworkImageProvider(coverUrl),
                      fit: BoxFit.cover,
                    )
                  : null,
              color: AppTheme.primary.withValues(alpha: 0.2),
            ),
            child: (coverUrl == null || coverUrl.isEmpty)
                ? Center(
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.1),
                        shape: BoxShape.circle,
                      ),
                      child: Text(
                        doubleInitial,
                        style: TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.bold,
                          color: Colors.white.withValues(alpha: 0.8),
                        ),
                      ),
                    ),
                  )
                : null,
          ),

          // Content
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Profile Image
                GestureDetector(
                  onTap: () => _navigateToSalonProfile(salon),
                  child: Container(
                    width: 60,
                    height: 60,
                    decoration: BoxDecoration(
                      color: AppTheme.primary.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: isDark ? Colors.grey[700]! : Colors.white,
                        width: 2,
                      ),
                      image: logoUrl != null && logoUrl.isNotEmpty
                          ? DecorationImage(
                              image: CachedNetworkImageProvider(logoUrl),
                              fit: BoxFit.cover,
                            )
                          : null,
                    ),
                    child: logoUrl == null || logoUrl.isEmpty
                        ? Center(
                            child: Text(
                              singleInitial,
                              style: const TextStyle(
                                fontSize: 24,
                                fontWeight: FontWeight.bold,
                                color: AppTheme.primary,
                              ),
                            ),
                          )
                        : null,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      GestureDetector(
                        onTap: () => _navigateToSalonProfile(salon),
                        child: Text(
                          name,
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.bold,
                            color: isDark ? Colors.white : Colors.black87,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (address.isNotEmpty)
                        Text(
                          address,
                          style: TextStyle(
                            fontSize: 12,
                            color: isDark ? Colors.white60 : Colors.grey[600],
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      if (description.isNotEmpty)
                        Text(
                          description,
                          style: TextStyle(
                            fontSize: 12,
                            color: isDark ? Colors.white70 : Colors.grey[500],
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Icon(
                            Icons.people,
                            size: 14,
                            color: isDark ? Colors.white70 : Colors.grey[500],
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '$followerCount followers',
                            style: TextStyle(
                              fontSize: 11,
                              color: isDark ? Colors.white70 : Colors.grey[500],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // Actions
          Divider(
            height: 1,
            color: isDark ? Colors.grey[700] : Colors.grey[200],
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(
              children: [
                Expanded(
                  child: TextButton.icon(
                    onPressed: () => _navigateToSalonProfile(salon),
                    icon: const Icon(
                      Icons.store,
                      size: 18,
                      color: AppTheme.primary,
                    ),
                    label: const Text(
                      'Profile',
                      style: TextStyle(fontSize: 13, color: AppTheme.primary),
                    ),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      foregroundColor: isDark ? Colors.white : AppTheme.primary,
                    ),
                  ),
                ),
                Container(
                  width: 1,
                  height: 25,
                  color: isDark ? Colors.grey[700] : Colors.grey[200],
                ),
                Expanded(
                  child: TextButton.icon(
                    onPressed: () => _navigateToBooking(salon),
                    icon: const Icon(
                      Icons.calendar_today,
                      size: 18,
                      color: Colors.green,
                    ),
                    label: const Text(
                      'Book Now',
                      style: TextStyle(fontSize: 13, color: Colors.green),
                    ),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      foregroundColor: Colors.green,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}