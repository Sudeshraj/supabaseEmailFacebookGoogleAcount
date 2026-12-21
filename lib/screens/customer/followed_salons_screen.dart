// Dashboard screen for customer to view their followed salons,
// search, filter, and unfollow salons

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_application_1/theme/app_theme.dart';
import 'package:flutter_application_1/extensions/context_extensions.dart';
import '../../services/timezone_service.dart';

class FollowedSalonsScreen extends StatefulWidget {
  const FollowedSalonsScreen({super.key});

  @override
  State<FollowedSalonsScreen> createState() => _FollowedSalonsScreenState();
}

class _FollowedSalonsScreenState extends State<FollowedSalonsScreen> {
  final supabase = Supabase.instance.client;

  List<Map<String, dynamic>> _followedSalons = [];
  bool _isLoading = true;
  String? _errorMessage;
  String _searchQuery = '';
  final TextEditingController _searchCtrl = TextEditingController();
  int _loadSeq = 0;
  final Set<int> _unfollowing = {};

  // Filter options
  String _selectedFilter = 'All'; // All, Most Popular, Newest

  final ScrollController _scrollController = ScrollController();
  final FocusNode _searchFocusNode = FocusNode();

  // ============================================
  // ✅ TIMEZONE
  // ============================================
  static const String _kDefaultSalonTimezone = 'Asia/Colombo';
  bool _isTimezoneLoaded = false;
  String _userTimezone = '';

  @override
  void initState() {
    super.initState();
    _initializeTimezone();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _searchCtrl.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  // ============================================
  // ✅ TIMEZONE INITIALIZATION
  // ============================================
  Future<void> _initializeTimezone() async {
    // a timezone failure must not leave the screen loading forever
    try {
      await TimezoneService.initialize();
      _userTimezone = TimezoneService.getCurrentTimezone();
    } catch (e) {
      debugPrint('⚠️ Timezone init failed: $e');
    }
    if (_userTimezone.isEmpty) {
      _userTimezone = _kDefaultSalonTimezone;
    }

    if (!mounted) return;
    setState(() {
      _isTimezoneLoaded = true;
    });

    debugPrint('✅ User timezone: $_userTimezone');

    await _loadFollowedSalons();
  }

  // ============================================
  // ✅ TIMEZONE HELPERS (SALON-SPECIFIC)
  // ============================================

  /// ✅ Normalize UTC time string to HH:mm:ss format
  String _normalizeUtcTime(String? utcTime) {
    if (utcTime == null || utcTime.isEmpty) return '';
    try {
      final parts = utcTime.split(':');
      if (parts.length < 2) return utcTime;
      final hour = parts[0].padLeft(2, '0');
      final minute = parts[1].padLeft(2, '0');
      final second = parts.length > 2 ? parts[2].padLeft(2, '0') : '00';
      return '$hour:$minute:$second';
    } catch (e) {
      return utcTime;
    }
  }

  /// ✅ UTC → Salon local time (using SALON timezone, NOT user TZ)
  String _utcToSalonTime(String? utcTime, String salonTimezone) {
    if (utcTime == null || utcTime.isEmpty) return '--:--';

    final tz = salonTimezone.isNotEmpty
        ? salonTimezone
        : _kDefaultSalonTimezone;

    try {
      // ✅ Normalize to HH:mm:ss
      final normalized = _normalizeUtcTime(utcTime);
      if (normalized.isEmpty) return '--:--';

      return TimezoneService.utcToLocalTimeRecurringWithTimezone(
        normalized,
        tz,
      );
    } catch (e) {
      debugPrint('❌ Error converting UTC to salon time: $e');
      return _formatTimeFallback(utcTime);
    }
  }

  /// ✅ UTC → User local time (reference only)
  String _utcToUserTime(String? utcTime, String salonTimezone) {
    if (utcTime == null || utcTime.isEmpty) return '';
    if (_userTimezone.isEmpty) return '';
    if (_userTimezone == salonTimezone) return '';

    try {
      final normalized = _normalizeUtcTime(utcTime);
      if (normalized.isEmpty) return '';

      return TimezoneService.utcToLocalTimeRecurringWithTimezone(
        normalized,
        _userTimezone,
      );
    } catch (e) {
      debugPrint('❌ Error converting UTC to user time: $e');
      return '';
    }
  }

  /// ✅ Fallback for time formatting errors
  String _formatTimeFallback(String timeStr) {
    try {
      final parts = timeStr.split(':');
      if (parts.length < 2) return timeStr;

      final hour = int.parse(parts[0]);
      final minute = int.parse(parts[1]);
      final period = hour >= 12 ? 'PM' : 'AM';
      final displayHour = hour % 12 == 0 ? 12 : hour % 12;
      return '$displayHour:${minute.toString().padLeft(2, '0')} $period';
    } catch (e) {
      return timeStr;
    }
  }

  /// ✅ Check if user timezone differs from salon timezone
  bool _isDifferentTimezone(String salonTimezone) {
    if (_userTimezone.isEmpty) return false;
    final tz = salonTimezone.isNotEmpty
        ? salonTimezone
        : _kDefaultSalonTimezone;
    return _userTimezone != tz;
  }

  // ============================================================
  // LOAD FOLLOWED SALONS
  // ============================================================
  Future<void> _loadFollowedSalons({bool showLoader = true}) async {
    if (!_isTimezoneLoaded) return;
    if (!mounted) return;

    final int seq = ++_loadSeq;
    bool stale() => !mounted || seq != _loadSeq;
    // pull-to-refresh / coming back keeps the list on screen
    final bool hadData = !showLoader && _followedSalons.isNotEmpty;

    if (!hadData) {
      setState(() {
        _isLoading = true;
        _errorMessage = null;
      });
    }

    try {
      final currentUser = supabase.auth.currentUser;
      if (currentUser == null) {
        if (stale()) return;
        setState(() {
          _errorMessage = 'Please login to view your followed businesses';
          _isLoading = false;
        });
        return;
      }

      final response = await supabase.rpc(
        'get_followed_salons_with_counts',
        params: {'p_customer_id': currentUser.id},
      );

      if (stale()) return;

      final list = response is List
          ? response
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList()
          : <Map<String, dynamic>>[];

      setState(() {
        _followedSalons = list;
        _errorMessage = null;
        _isLoading = false;
      });
      debugPrint('✅ Loaded ${list.length} followed salons');
    } catch (e) {
      debugPrint('❌ Error loading followed salons: $e');
      if (stale()) return;
      if (hadData) {
        setState(() => _isLoading = false);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not refresh. Please try again.'),
            behavior: SnackBarBehavior.floating,
          ),
        );
        return;
      }
      setState(() {
        _errorMessage =
            'Could not load your followed businesses.\nPlease check your connection and try again.';
        _isLoading = false;
      });
    }
  }

  // ============================================================
  // FILTER AND SEARCH
  // ============================================================
  List<Map<String, dynamic>> get _filteredSalons {
    var filtered = List<Map<String, dynamic>>.from(_followedSalons);

    if (_searchQuery.trim().isNotEmpty) {
      filtered = filtered.where((salon) {
        final name = (salon['name'] as String?)?.toLowerCase() ?? '';
        final address = (salon['address'] as String?)?.toLowerCase() ?? '';
        final query = _searchQuery.trim().toLowerCase();
        return name.contains(query) || address.contains(query);
      }).toList();
    }

    switch (_selectedFilter) {
      case 'Most Popular':
        filtered.sort(
          (a, b) => ((b['follower_count'] as num?)?.toInt() ?? 0).compareTo(
            (a['follower_count'] as num?)?.toInt() ?? 0,
          ),
        );
        break;
      case 'Newest':
        filtered.sort(
          (a, b) => ((b['id'] as num?)?.toInt() ?? 0).compareTo(
            (a['id'] as num?)?.toInt() ?? 0,
          ),
        );
        break;
      default:
        filtered.sort(
          (a, b) => ((a['name'] as String?) ?? '')
              .toLowerCase()
              .compareTo(((b['name'] as String?) ?? '').toLowerCase()),
        );
        break;
    }

    return filtered;
  }

  // ============================================================
  // UNFOLLOW SALON
  // ============================================================
  Future<void> _unfollowSalon(int salonId, String salonName) async {
    if (_unfollowing.contains(salonId)) return;
    final isDark = context.isDarkMode;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          'Unfollow Business',
          style: TextStyle(color: isDark ? Colors.white : Colors.black87),
        ),
        content: Text(
          'Are you sure you want to unfollow "$salonName"?\n\n'
          'You will no longer receive updates from this business.',
          style: TextStyle(color: isDark ? Colors.white70 : Colors.black87),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(
              'Cancel',
              style: TextStyle(
                color: isDark ? Colors.white60 : Colors.black87,
              ),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            child: const Text('Unfollow'),
          ),
        ],
      ),
    );

    if (confirm != true || !mounted) return;

    _unfollowing.add(salonId);
    try {
      final currentUser = supabase.auth.currentUser;
      if (currentUser == null) {
        _showSnack('Please login again.', Colors.red);
        return;
      }

      await supabase
          .from('salon_followers')
          .delete()
          .eq('customer_id', currentUser.id)
          .eq('salon_id', salonId);

      if (!mounted) return;
      setState(() {
        _followedSalons.removeWhere(
          (s) => (s['id'] as num?)?.toInt() == salonId,
        );
      });

      _showSnack('Unfollowed "$salonName"', Colors.green);
    } catch (e) {
      debugPrint('❌ Error unfollowing salon: $e');
      _showSnack(
        'Could not unfollow. Please check your connection and try again.',
        Colors.red,
      );
    } finally {
      _unfollowing.remove(salonId);
    }
  }

  void _showSnack(String msg, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: color),
    );
  }

  // ============================================================
  // NAVIGATION
  // ============================================================
  // the customer may follow / unfollow on the next screen: reload on return
  Future<void> _viewSalonDetails(Map<String, dynamic> salon) async {
    await context.push('/customer/salon-profile', extra: salon);
    if (mounted) _loadFollowedSalons(showLoader: false);
  }

  Future<void> _bookAppointment(Map<String, dynamic> salon) async {
    await context.push('/customer/booking-flow', extra: salon);
    if (mounted) _loadFollowedSalons(showLoader: false);
  }

  // ============================================================
  // BUILD
  // ============================================================
  @override
  Widget build(BuildContext context) {
    final isDark = context.isDarkMode;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isWeb = screenWidth > 800;
    final filteredSalons = _filteredSalons;

    if (!_isTimezoneLoaded) {
      return Scaffold(
        backgroundColor: isDark
            ? const Color(0xFF121212)
            : const Color(0xFFF8F9FA),
        appBar: AppBar(
          title: const Text(
            'My Businesses',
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
        ),
        body: const Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              CircularProgressIndicator(color: AppTheme.primary),
              SizedBox(height: 16),
              Text('Loading timezone...'),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: isDark
          ? const Color(0xFF121212)
          : const Color(0xFFF8F9FA),
      appBar: AppBar(
        title: const Text(
          'My Businesses',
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
      ),
      body: SafeArea(
        child: _isLoading
            ? Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    CircularProgressIndicator(color: AppTheme.primary),
                    const SizedBox(height: 16),
                    Text(
                      'Loading your businesses...',
                      style: TextStyle(
                        color: isDark ? Colors.white60 : Colors.black87,
                      ),
                    ),
                  ],
                ),
              )
            : _errorMessage != null
                ? _buildErrorState(isDark)
                : isWeb
                    ? _buildWebLayout(filteredSalons)
                    : _buildMobileLayout(filteredSalons),
      ),
    );
  }

  // ✅ ERROR STATE
  Widget _buildErrorState(bool isDark) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.error_outline,
            size: 64,
            color: isDark ? Colors.white30 : Colors.grey[400],
          ),
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(
              _errorMessage!,
              style: TextStyle(
                color: isDark ? Colors.white60 : Colors.grey[600],
              ),
              textAlign: TextAlign.center,
            ),
          ),
          const SizedBox(height: 24),
          ElevatedButton(
            onPressed: () => _loadFollowedSalons(),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.primary,
              foregroundColor: Colors.white,
            ),
            child: const Text('Retry'),
          ),
        ],
      ),
    );
  }

  // ✅ WEB LAYOUT
  Widget _buildWebLayout(List<Map<String, dynamic>> filteredSalons) {
    final isDark = context.isDarkMode;

    // The white "card" (1200px max width) is drawn as a background layer.
    // The content on top spans the FULL screen width, so the scrollbar sits at
    // the far-right edge of the screen. The 1200px centering is applied with
    // horizontal padding, so everything looks the same as before.
    return Stack(
      children: [
        // Background card
        Positioned.fill(
          child: Center(
            child: Container(
              constraints: const BoxConstraints(maxWidth: 1200),
              decoration: BoxDecoration(
                color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
                borderRadius: BorderRadius.circular(16),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: isDark ? 0.3 : 0.05),
                    blurRadius: 20,
                    offset: const Offset(0, 4),
                  ),
                ],
                border: Border.all(
                  color: isDark ? Colors.grey[700]! : Colors.grey[200]!,
                  width: 0.5,
                ),
              ),
            ),
          ),
        ),

        // Content (full width)
        Positioned.fill(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final double side = ((constraints.maxWidth - 1200) / 2)
                  .clamp(0.0, double.infinity);

              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Column(
                  children: [
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: side + 16),
                      child: Column(
                        children: [
                          _buildSearchBar(),
                          const SizedBox(height: 12),
                          if (_followedSalons.isNotEmpty) _buildFilterBar(),
                          if (filteredSalons.isNotEmpty)
                            _buildSalonCount(filteredSalons),
                        ],
                      ),
                    ),
                    Expanded(
                      child: filteredSalons.isEmpty
                          ? Padding(
                              padding:
                                  EdgeInsets.symmetric(horizontal: side + 16),
                              child: _buildEmptyState(),
                            )
                          : Scrollbar(
                              controller: _scrollController,
                              thumbVisibility: true,
                              trackVisibility: true,
                              thickness: 8.0,
                              radius: const Radius.circular(10),
                              scrollbarOrientation: ScrollbarOrientation.right,
                              child: ListView.builder(
                                controller: _scrollController,
                                physics: const AlwaysScrollableScrollPhysics(),
                                padding: EdgeInsets.symmetric(
                                  horizontal: side + 32,
                                  vertical: 16,
                                ),
                                itemCount: filteredSalons.length,
                                itemBuilder: (context, index) {
                                  final salon = filteredSalons[index];
                                  return _buildSalonCard(salon);
                                },
                              ),
                            ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  // ✅ MOBILE LAYOUT
  Widget _buildMobileLayout(List<Map<String, dynamic>> filteredSalons) {
    final isDark = context.isDarkMode;

    return Container(
      color: isDark ? const Color(0xFF121212) : const Color(0xFFF8F9FA),
      child: Column(
        children: [
          _buildSearchBar(),
          const SizedBox(height: 8),
          if (_followedSalons.isNotEmpty) _buildFilterBar(),
          if (filteredSalons.isNotEmpty) _buildSalonCount(filteredSalons),
          Expanded(
            child: filteredSalons.isEmpty
                ? _buildEmptyState()
                : RefreshIndicator(
                    color: AppTheme.primary,
                    onRefresh: () => _loadFollowedSalons(showLoader: false),
                    child: ListView.builder(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.all(16),
                      itemCount: filteredSalons.length,
                      itemBuilder: (context, index) {
                        final salon = filteredSalons[index];
                        return _buildSalonCard(salon);
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  // ✅ SEARCH BAR
  Widget _buildSearchBar() {
    final isDark = context.isDarkMode;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF2A2A2A) : Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
        border: Border.all(
          color: isDark ? Colors.grey[700]! : Colors.grey[200]!,
          width: 0.5,
        ),
      ),
      child: TextField(
        controller: _searchCtrl,
        focusNode: _searchFocusNode,
        onChanged: (value) {
          setState(() {
            _searchQuery = value;
          });
        },
        style: TextStyle(
          color: isDark ? Colors.white : Colors.black87,
          fontSize: 14,
        ),
        decoration: InputDecoration(
          hintText: '🔍 Search your followed businesses...',
          hintStyle: TextStyle(
            color: isDark ? Colors.white70 : Colors.grey[400],
            fontSize: 13,
          ),
          prefixIcon: Icon(
            Icons.search,
            color: isDark ? Colors.white70 : Colors.grey,
            size: 20,
          ),
          suffixIcon: _searchQuery.isNotEmpty
              ? IconButton(
                  icon: Icon(
                    Icons.clear,
                    size: 18,
                    color: isDark ? Colors.white70 : Colors.grey,
                  ),
                  onPressed: () {
                    _searchCtrl.clear();
                    setState(() {
                      _searchQuery = '';
                    });
                    _searchFocusNode.unfocus();
                  },
                )
              : null,
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 12,
          ),
        ),
      ),
    );
  }

  // ✅ FILTER BAR
  Widget _buildFilterBar() {
    final isDark = context.isDarkMode;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      child: Row(
        children: [
          Text(
            'Sort:',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: isDark ? Colors.white : Colors.black87,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: ['All', 'Most Popular', 'Newest'].map((filter) {
                  final isSelected = _selectedFilter == filter;
                  return Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: FilterChip(
                      label: Text(
                        filter,
                        style: TextStyle(
                          fontSize: 11,
                          color: isSelected
                              ? Colors.white
                              : (isDark ? Colors.white70 : Colors.grey[700]),
                        ),
                      ),
                      selected: isSelected,
                      onSelected: (selected) {
                        setState(() {
                          _selectedFilter = selected ? filter : 'All';
                        });
                      },
                      backgroundColor: isDark
                          ? const Color(0xFF2A2A2A)
                          : Colors.grey[100],
                      selectedColor: AppTheme.primary,
                      checkmarkColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                  );
                }).toList(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ✅ SALON COUNT
  Widget _buildSalonCount(List<Map<String, dynamic>> filteredSalons) {
    final isDark = context.isDarkMode;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Row(
        children: [
          Text(
            '${filteredSalons.length} ${filteredSalons.length > 1 ? 'businesses' : 'business'}',
            style: TextStyle(
              fontSize: 13,
              color: isDark ? Colors.white60 : Colors.grey[600],
            ),
          ),
          const Spacer(),
          if (_searchQuery.isNotEmpty)
            Flexible(
              child: Text(
                'Showing results for "$_searchQuery"',
                style: TextStyle(
                  fontSize: 12,
                  color: isDark ? Colors.white70 : Colors.grey[500],
                  fontStyle: FontStyle.italic,
                ),
                overflow: TextOverflow.ellipsis,
                maxLines: 1,
              ),
            ),
        ],
      ),
    );
  }

  // ✅ EMPTY STATE
  Widget _buildEmptyState() {
    final isDark = context.isDarkMode;

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.store_mall_directory,
              size: 80,
              color: isDark ? Colors.white70 : Colors.grey[300],
            ),
            const SizedBox(height: 16),
            Text(
              _searchQuery.isNotEmpty
                  ? 'No businesses found matching "$_searchQuery"'
                  : 'You haven\'t followed any businesses yet',
              style: TextStyle(
                fontSize: 16,
                color: isDark ? Colors.white60 : Colors.grey[600],
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              'Follow businesses to get updates and book appointments',
              style: TextStyle(
                fontSize: 14,
                color: isDark ? Colors.white70 : Colors.grey[400],
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            ElevatedButton.icon(
              onPressed: () async {
                await context.push('/customer/search-salons');
                if (mounted) _loadFollowedSalons(showLoader: false);
              },
              icon: const Icon(Icons.search),
              label: const Text('Find Businesses to Follow'),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primary,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 12,
                ),
              ),
            ),
            if (_searchQuery.isNotEmpty)
              TextButton(
                onPressed: () {
                  _searchCtrl.clear();
                  setState(() {
                    _searchQuery = '';
                  });
                },
                child: const Text(
                  'Clear Search',
                  style: TextStyle(color: AppTheme.primary),
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ============================================================
  // ✅ SALON CARD
  // ✅ Salon timezone for hours
  // ✅ User timezone reference
  // ✅ Timezone name display
  // ============================================================
  Widget _buildSalonCard(Map<String, dynamic> salon) {
    final isDark = context.isDarkMode;
    final name = salon['name']?.toString() ?? 'Business';
    final address = salon['address']?.toString() ?? '';
    final logoUrl = salon['logo_url']?.toString();
    final followerCount = (salon['follower_count'] as num?)?.toInt() ?? 0;
    final bookingCount = (salon['booking_count'] as num?)?.toInt() ?? 0;

    // ✅ Null-safe salonId
    final int? salonId = (salon['id'] as num?)?.toInt();
    if (salonId == null) {
      return const SizedBox.shrink();
    }

    // ✅ Salon timezone
    final salonTimezoneRaw = salon['timezone']?.toString();
    final salonTimezone = (salonTimezoneRaw != null &&
            salonTimezoneRaw.isNotEmpty)
        ? salonTimezoneRaw
        : _kDefaultSalonTimezone;

    // ✅ Convert UTC → Salon local time
    final openTimeSalon = _utcToSalonTime(
      salon['open_time']?.toString(),
      salonTimezone,
    );
    final closeTimeSalon = _utcToSalonTime(
      salon['close_time']?.toString(),
      salonTimezone,
    );

    // ✅ Convert UTC → User local time (reference)
    final showUserTime = _isDifferentTimezone(salonTimezone);
    final openTimeUser = showUserTime
        ? _utcToUserTime(salon['open_time']?.toString(), salonTimezone)
        : '';
    final closeTimeUser = showUserTime
        ? _utcToUserTime(salon['close_time']?.toString(), salonTimezone)
        : '';
    final hasUserTime = openTimeUser.isNotEmpty && closeTimeUser.isNotEmpty;

    // ✅ Timezone flag
    final tzFlag = TimezoneService.getTimezoneFlagFor(salonTimezone);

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
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Container(
                  width: 65,
                  height: 65,
                  decoration: BoxDecoration(
                    color: AppTheme.primary.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(16),
                    image: logoUrl != null && logoUrl.isNotEmpty
                        ? DecorationImage(
                            image: CachedNetworkImageProvider(
                              logoUrl,
                              errorListener: (_) {},
                            ),
                            fit: BoxFit.cover,
                          )
                        : null,
                  ),
                  child: logoUrl == null || logoUrl.isEmpty
                      ? Center(
                          child: Text(
                            name.isNotEmpty
                                ? name.substring(0, 1).toUpperCase()
                                : 'S',
                            style: const TextStyle(
                              fontSize: 28,
                              fontWeight: FontWeight.bold,
                              color: AppTheme.primary,
                            ),
                          ),
                        )
                      : null,
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                          color: isDark ? Colors.white : Colors.black87,
                        ),
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                      ),
                      const SizedBox(height: 4),
                      if (address.isNotEmpty)
                        Row(
                          children: [
                            Icon(
                              Icons.location_on,
                              size: 14,
                              color:
                                  isDark ? Colors.white60 : Colors.grey[500],
                            ),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                address,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: isDark
                                      ? Colors.white70
                                      : Colors.grey[600],
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      const SizedBox(height: 4),

                      // ✅ Salon hours (salon timezone) + flag
                      if (openTimeSalon != '--:--' || closeTimeSalon != '--:--')
                      Row(
                        children: [
                          Icon(
                            Icons.access_time,
                            size: 14,
                            color: isDark ? Colors.white60 : Colors.grey[500],
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              '$openTimeSalon - $closeTimeSalon',
                              style: TextStyle(
                                fontSize: 12,
                                color: isDark
                                    ? Colors.white70
                                    : Colors.grey[600],
                              ),
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                            ),
                          ),
                          // ✅ Timezone flag
                          Text(
                            tzFlag,
                            style: const TextStyle(fontSize: 12),
                          ),
                        ],
                      ),

                      // ✅ User time reference (if different)
                      if (hasUserTime) ...[
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            Icon(
                              Icons.person_outline,
                              size: 11,
                              color: isDark
                                  ? Colors.blue[300]
                                  : Colors.blue[700],
                            ),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                'Your time: $openTimeUser - $closeTimeUser',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontStyle: FontStyle.italic,
                                  color: isDark
                                      ? Colors.blue[300]
                                      : Colors.blue[700],
                                ),
                                overflow: TextOverflow.ellipsis,
                                maxLines: 1,
                              ),
                            ),
                          ],
                        ),
                      ],

                      const SizedBox(height: 4),
                      // ✅ Followers + Bookings
                      Row(
                        children: [
                          Icon(
                            Icons.people,
                            size: 14,
                            color: isDark ? Colors.white60 : Colors.grey[500],
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '$followerCount followers',
                            style: TextStyle(
                              fontSize: 11,
                              color:
                                  isDark ? Colors.white60 : Colors.grey[500],
                            ),
                          ),
                          const SizedBox(width: 12),
                          Icon(
                            Icons.event_available,
                            size: 14,
                            color: isDark ? Colors.white60 : Colors.grey[500],
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              '$bookingCount bookings',
                              style: TextStyle(
                                fontSize: 11,
                                color: isDark
                                    ? Colors.white60
                                    : Colors.grey[500],
                              ),
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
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
                    onPressed: () => _viewSalonDetails(salon),
                    icon: const Icon(
                      Icons.info_outline,
                      size: 18,
                      color: AppTheme.primary,
                    ),
                    label: const Text(
                      'Details',
                      style: TextStyle(
                        fontSize: 13,
                        color: AppTheme.primary,
                      ),
                    ),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      foregroundColor:
                          isDark ? Colors.white : AppTheme.primary,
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
                    onPressed: () => _bookAppointment(salon),
                    icon: const Icon(
                      Icons.calendar_today,
                      size: 18,
                      color: Colors.green,
                    ),
                    label: const Text(
                      'Book',
                      style: TextStyle(fontSize: 13, color: Colors.green),
                    ),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      foregroundColor: Colors.green,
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
                    onPressed: () => _unfollowSalon(salonId, name),
                    icon: Icon(
                      Icons.star_border,
                      size: 18,
                      color: isDark ? Colors.orange.shade300 : Colors.orange,
                    ),
                    label: Text(
                      'Unfollow',
                      style: TextStyle(
                        fontSize: 13,
                        color:
                            isDark ? Colors.orange.shade300 : Colors.orange,
                      ),
                    ),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      foregroundColor:
                          isDark ? Colors.orange.shade300 : Colors.orange,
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