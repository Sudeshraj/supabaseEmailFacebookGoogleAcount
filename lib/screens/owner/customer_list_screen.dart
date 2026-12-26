// Customer list screen for owners and barbers (customer role: own profile)
//  - search + stats + filters scroll together with the cards (one scroll view)
//  - web: scrollbar always visible at the far-right edge of the screen
//  - cards: 1 per row on phones, up to 3 per row on web, all equal size
//  - pull-down refresh
// Uses widgets/appointment_ui.dart (ApptList) for the card grid.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_application_1/extensions/context_extensions.dart';
import 'package:flutter_application_1/theme/app_theme.dart';
import 'package:flutter_application_1/widgets/appointment_ui.dart';

/// Error whose message is safe to show to the user.
class _CustomersError implements Exception {
  final String message;
  const _CustomersError(this.message);
  @override
  String toString() => message;
}

class _CustomerData {
  final List<Map<String, dynamic>> customers;
  final int followers;
  final int bookings;
  const _CustomerData(this.customers, this.followers, this.bookings);
}

class CustomerListScreen extends StatefulWidget {
  final String? salonId;
  final String role; // 'owner', 'barber', 'customer'

  const CustomerListScreen({super.key, this.salonId, required this.role});

  @override
  State<CustomerListScreen> createState() => _CustomerListScreenState();
}

class _CustomerListScreenState extends State<CustomerListScreen> {
  final supabase = Supabase.instance.client;

  // max content width on web (header + cards are centered inside this)
  static const double _kMaxContentWidth = 1300;

  static const int _kPageSize = 1000;

  List<Map<String, dynamic>> _customers = [];
  bool _isLoading = true;
  bool _hasData = false;
  int _loadSeq = 0; // stale-response guard
  String? _errorMessage;
  String _searchQuery = '';
  String? _selectedSalonName;
  int _totalCustomers = 0;
  int _totalFollowers = 0;
  int _totalBookings = 0;

  // Filter options
  String _selectedFilter = 'All'; // All, Followers, Bookings, Newest
  bool _showFilterOptions = false;

  // ✅ Search text controller — clear button actually clears the field
  final TextEditingController _searchController = TextEditingController();

  /// Owner has followers, barber does not
  bool get _showFollowers => widget.role == 'owner';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadData();
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor: Colors.red[700],
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  String _friendlyError(Object e) {
    if (e is _CustomersError) return e.message;
    return 'Could not load customers. Please check your connection and try again.';
  }

  /// Returns true on success (or when superseded by a newer load).
  /// [showLoader] = full-screen spinner; otherwise old data stays visible.
  /// [keepOnError] = on failure keep old data and show a snackbar.
  Future<bool> _loadData({
    bool showLoader = true,
    bool keepOnError = false,
  }) async {
    if (!mounted) return true;
    final seq = ++_loadSeq;

    if (showLoader) {
      setState(() {
        _isLoading = true;
        _errorMessage = null;
      });
    }

    try {
      final currentUser = supabase.auth.currentUser;
      if (currentUser == null) {
        throw const _CustomersError('Please login to view customers');
      }

      final role = widget.role;
      if (role != 'owner' && role != 'barber' && role != 'customer') {
        throw const _CustomersError(
          'Customers are not available for this account',
        );
      }

      int? salonIdInt;
      final rawSalonId = widget.salonId;
      if (rawSalonId != null && rawSalonId.isNotEmpty) {
        salonIdInt = int.tryParse(rawSalonId);
        if (salonIdInt == null) {
          throw const _CustomersError('Invalid business ID');
        }
      }
      if (role == 'owner' && salonIdInt == null) {
        throw const _CustomersError('No business selected');
      }

      // Business name (not critical - ignore failures)
      String? salonName;
      if (salonIdInt != null) {
        try {
          final salonResponse = await supabase
              .from('salons')
              .select('name')
              .eq('id', salonIdInt)
              .maybeSingle();
          final name = salonResponse?['name']?.toString();
          if (name != null && name.isNotEmpty) salonName = name;
        } catch (e) {
          debugPrint('Could not load business name: $e');
        }
      }

      final _CustomerData data;
      if (role == 'customer') {
        data = await _loadCustomerData(currentUser.id);
      } else if (role == 'barber') {
        data = await _loadBarberCustomers(currentUser.id, salonIdInt);
      } else {
        data = await _loadSalonCustomers(salonIdInt!);
      }

      if (seq != _loadSeq) return true;
      if (!mounted) return true;

      setState(() {
        if (salonName != null) _selectedSalonName = salonName;
        _customers = data.customers;
        _totalCustomers = data.customers.length;
        _totalFollowers = data.followers;
        _totalBookings = data.bookings;
        _hasData = true;
        _errorMessage = null;
        _isLoading = false;
      });
      return true;
    } catch (e) {
      debugPrint('Customers load error: $e');
      if (!mounted) return true;
      if (seq != _loadSeq) return true;

      final message = _friendlyError(e);
      if (keepOnError && _hasData) {
        setState(() => _isLoading = false);
        _snack(message);
      } else {
        setState(() {
          _errorMessage = message;
          _hasData = false;
          _customers = [];
          _totalCustomers = 0;
          _totalFollowers = 0;
          _totalBookings = 0;
          _isLoading = false;
        });
      }
      return false;
    }
  }

  // Supabase returns max 1000 rows per request -> read page by page
  Future<List<Map<String, dynamic>>> _fetchAll(
    dynamic Function(int from, int to) build,
  ) async {
    final all = <Map<String, dynamic>>[];
    var from = 0;
    while (true) {
      final res = await build(from, from + _kPageSize - 1);
      final page = res is List ? res : const [];
      for (final r in page) {
        if (r is Map) all.add(Map<String, dynamic>.from(r));
      }
      if (page.length < _kPageSize) break;
      from += _kPageSize;
      if (from > 100000) break; // safety stop
    }
    return all;
  }

  // ============================================================
  // LOAD CUSTOMER DATA (for customer role)
  // ============================================================
  Future<_CustomerData> _loadCustomerData(String userId) async {
    final response = await supabase
        .from('profiles')
        .select('''
          id,
          full_name,
          email,
          phone,
          avatar_url,
          created_at,
          extra_data
        ''')
        .eq('id', userId)
        .maybeSingle();

    if (response == null) {
      throw const _CustomersError('Profile not found');
    }

    final bookingsResponse = await supabase
        .from('appointments')
        .select('id')
        .eq('customer_id', userId)
        .eq('status', 'completed');

    final bookingCount = bookingsResponse.length;

    return _CustomerData(
      [
        {
          'id': response['id'],
          'full_name': response['full_name'] ?? 'Unknown',
          'email': response['email'] ?? '',
          'phone': response['phone'] ?? '',
          'avatar_url': response['avatar_url'],
          'created_at': response['created_at'],
          'booking_count': bookingCount,
          'is_current_user': true,
          'is_follower': false,
          'followed_at': null,
        },
      ],
      0,
      bookingCount,
    );
  }

  // ============================================================
  // LOAD EMPLOYEE CUSTOMERS
  //  - customers of this employee's completed appointments
  //  - no followers for an employee
  // ============================================================
  Future<_CustomerData> _loadBarberCustomers(
    String barberId,
    int? salonIdInt,
  ) async {
    final rows = await _fetchAll((from, to) {
      var query = supabase
          .from('appointments')
          .select('''
            customer_id,
            salon_id,
            appointment_date,
            profiles!appointments_customer_id_fkey (
              id,
              full_name,
              email,
              phone,
              avatar_url,
              created_at
            )
          ''')
          .eq('barber_id', barberId)
          .eq('status', 'completed');

      // Only the business passed from the dashboard
      if (salonIdInt != null) {
        query = query.eq('salon_id', salonIdInt);
      }

      return query
          .order('appointment_date', ascending: false)
          .order('id', ascending: false)
          .range(from, to);
    });

    final Map<String, Map<String, dynamic>> customerMap = {};

    for (final appointment in rows) {
      final profile = appointment['profiles'];
      if (profile is! Map) continue;

      final customerId = (profile['id'] ?? appointment['customer_id'])
          ?.toString();
      if (customerId == null || customerId.isEmpty) continue;

      final entry = customerMap.putIfAbsent(
        customerId,
        () => {
          'id': customerId,
          'full_name': profile['full_name'] ?? 'Unknown',
          'email': profile['email'] ?? '',
          'phone': profile['phone'] ?? '',
          'avatar_url': profile['avatar_url'],
          'created_at': profile['created_at'],
          'booking_count': 0,
          'is_follower': false,
          'followed_at': null,
        },
      );
      entry['booking_count'] = (entry['booking_count'] as int) + 1;
    }

    final customers = customerMap.values.toList()
      ..sort(
        (a, b) =>
            (b['booking_count'] as int).compareTo(a['booking_count'] as int),
      );

    final totalBookings = customers.fold<int>(
      0,
      (sum, c) => sum + (c['booking_count'] as int),
    );

    return _CustomerData(customers, 0, totalBookings);
  }

  // ============================================================
  // LOAD BUSINESS CUSTOMERS (for owner) - uses RPC
  // ============================================================
  Future<_CustomerData> _loadSalonCustomers(int salonIdInt) async {
    // Single RPC call - returns all customers with aggregates
    final response = await supabase.rpc(
      'get_salon_customers',
      params: {'p_salon_id': salonIdInt},
    );

    final List<Map<String, dynamic>> customers = [];
    int followerCount = 0;
    int totalBookings = 0;

    final list = response is List ? response : const [];
    for (final row in list) {
      if (row is! Map) continue;

      final bookingCount = (row['booking_count'] as num?)?.toInt() ?? 0;
      final isFollower = row['is_follower'] == true;

      if (isFollower) followerCount++;
      totalBookings += bookingCount;

      customers.add({
        'id': row['customer_id'],
        'full_name': row['full_name'] ?? 'Unknown',
        'email': row['email'] ?? '',
        'phone': row['phone'] ?? '',
        'avatar_url': row['avatar_url'],
        'created_at': row['created_at'],
        'booking_count': bookingCount,
        'is_follower': isFollower,
        'followed_at': row['followed_at'],
      });
    }

    // Sort: bookings desc -> followers first
    customers.sort((a, b) {
      final bookingCompare = (b['booking_count'] as int).compareTo(
        a['booking_count'] as int,
      );
      if (bookingCompare != 0) return bookingCompare;
      if (a['is_follower'] == true && b['is_follower'] == false) return -1;
      if (a['is_follower'] == false && b['is_follower'] == true) return 1;
      return 0;
    });

    return _CustomerData(customers, followerCount, totalBookings);
  }

  // ============================================================
  // FILTER AND SEARCH
  // ============================================================
  List<Map<String, dynamic>> get _filteredCustomers {
    var filtered = List<Map<String, dynamic>>.from(_customers);

    if (_searchQuery.isNotEmpty) {
      filtered = filtered.where((customer) {
        final name = (customer['full_name']?.toString() ?? '').toLowerCase();
        final email = (customer['email']?.toString() ?? '').toLowerCase();
        final phone = (customer['phone']?.toString() ?? '').toLowerCase();
        final query = _searchQuery.toLowerCase();
        return name.contains(query) ||
            email.contains(query) ||
            phone.contains(query);
      }).toList();
    }

    switch (_selectedFilter) {
      case 'Followers':
        filtered = filtered.where((c) => c['is_follower'] == true).toList();
        filtered.sort(
          (a, b) => (b['followed_at'] ?? '').toString().compareTo(
            (a['followed_at'] ?? '').toString(),
          ),
        );
        break;
      case 'Bookings':
        filtered = filtered
            .where((c) => (c['booking_count'] as int) > 0)
            .toList();
        filtered.sort(
          (a, b) =>
              (b['booking_count'] as int).compareTo(a['booking_count'] as int),
        );
        break;
      case 'Newest':
        filtered.sort(
          (a, b) => (b['created_at'] ?? '').toString().compareTo(
            (a['created_at'] ?? '').toString(),
          ),
        );
        break;
      default:
        break;
    }

    return filtered;
  }

  // ============================================================
  // VIEW CUSTOMER DETAILS
  // ============================================================
  void _viewCustomerDetails(Map<String, dynamic> customer) {
    final isDark = context.isDarkMode;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      constraints: const BoxConstraints(maxWidth: 640),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => CustomerDetailsSheet(
        customer: customer,
        showFollowers: _showFollowers,
      ),
    );
  }

  // ============================================================
  // BUILD
  // ============================================================
  @override
  Widget build(BuildContext context) {
    final isDark = context.isDarkMode;
    final isWeb = MediaQuery.sizeOf(context).width > 800;

    return Scaffold(
      backgroundColor: isDark ? const Color(0xFF121212) : Colors.grey[100],
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: isWeb
              ? CrossAxisAlignment.center
              : CrossAxisAlignment.start,
          children: [
            Text(
              widget.role == 'customer' ? 'My Profile' : 'Customers',
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
            if (_selectedSalonName != null)
              Text(
                _selectedSalonName!,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.normal,
                  color: Colors.white70,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
          ],
        ),
        backgroundColor: AppTheme.primary,
        foregroundColor: Colors.white,
        elevation: 0,
        centerTitle: isWeb,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.white),
          onPressed: () => Navigator.of(context).maybePop(),
          tooltip: 'Back',
        ),
        actions: [
          if (widget.role != 'customer')
            IconButton(
              tooltip: 'Filter',
              icon: Icon(
                _showFilterOptions
                    ? Icons.filter_list
                    : Icons.filter_list_outlined,
                color: Colors.white,
              ),
              onPressed: () {
                setState(() {
                  _showFilterOptions = !_showFilterOptions;
                });
              },
            ),
        ],
      ),
      body: SafeArea(
        child: _isLoading
            ? Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const CircularProgressIndicator(color: AppTheme.primary),
                    const SizedBox(height: 16),
                    Text(
                      'Loading customers...',
                      style: TextStyle(
                        color: isDark ? Colors.white60 : Colors.grey,
                      ),
                    ),
                  ],
                ),
              )
            : _errorMessage != null
            ? ApptMessageView(
                icon: Icons.error_outline,
                message: _errorMessage!,
                isDark: isDark,
                buttonText: 'Retry',
                onPressed: () => _loadData(),
              )
            : _content(isDark, isWeb),
      ),
    );
  }

  Widget _content(bool dark, bool isWeb) {
    final filtered = _filteredCustomers;

    // ONE scroll view: header + cards. The list builds the grid itself
    // (equal width + height cards, up to 3 per row on web).
    return ApptList(
      header: _header(dark, isWeb ? 20.0 : 12.0, filtered.length),
      maxContentWidth: _kMaxContentWidth,
      items: filtered,
      isDark: dark,
      onRefresh: () async {
        await _loadData(showLoader: false, keepOnError: true);
      },
      emptyText: _searchQuery.isNotEmpty
          ? 'No customers found matching "$_searchQuery"'
          : 'No customers yet',
      emptySub: _searchQuery.isNotEmpty
          ? 'Clear the search to see everyone'
          : 'Your customers will appear here',
      cardBuilder: (c) => _buildCustomerCard(c),
    );
  }

  // ============================================================
  // HEADER: search + stats + filters + count (scrolls with the cards)
  // ============================================================
  Widget _header(bool dark, double side, int shownCount) {
    return Padding(
      padding: EdgeInsets.fromLTRB(side, 12, side, 0),
      child: Column(
        children: [
          _searchBox(dark),
          if (widget.role == 'owner' || widget.role == 'barber') ...[
            const SizedBox(height: 10),
            _buildStatsHeader(dark),
          ],
          if (_showFilterOptions && widget.role != 'customer') ...[
            const SizedBox(height: 10),
            _filterPanel(dark),
          ],
          if (shownCount > 0) ...[
            const SizedBox(height: 10),
            _countRow(dark, shownCount),
          ],
          const SizedBox(height: 6),
        ],
      ),
    );
  }

  Widget _searchBox(bool dark) {
    return Container(
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF2A2A2A) : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: dark ? Colors.grey[800]! : Colors.grey[300]!),
      ),
      child: Row(
        children: [
          const SizedBox(width: 12),
          Icon(
            Icons.search,
            size: 20,
            color: dark ? Colors.grey[400] : Colors.grey[500],
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _searchController,
              onChanged: (v) => setState(() => _searchQuery = v.trim()),
              style: TextStyle(
                fontSize: 14,
                color: dark ? Colors.white : Colors.black87,
              ),
              decoration: InputDecoration(
                hintText: 'Search customers by name, email or phone...',
                hintStyle: TextStyle(
                  fontSize: 14,
                  color: dark ? Colors.grey[500] : Colors.grey[400],
                ),
                border: InputBorder.none,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 14),
              ),
            ),
          ),
          if (_searchQuery.isNotEmpty)
            IconButton(
              icon: Icon(
                Icons.close,
                size: 18,
                color: dark ? Colors.grey[400] : Colors.grey[500],
              ),
              onPressed: () {
                _searchController.clear();
                setState(() => _searchQuery = '');
              },
            ),
        ],
      ),
    );
  }

  Widget _buildStatsHeader(bool dark) {
    if (_customers.isEmpty) return const SizedBox.shrink();

    Widget divider() => Container(
      width: 1,
      height: 30,
      color: dark ? Colors.grey[800] : Colors.grey[300],
    );

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF1E1E1E) : Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 4,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceAround,
        children: [
          _buildStatItem(
            icon: Icons.people,
            label: 'Total',
            value: '$_totalCustomers',
            color: Colors.blue,
            dark: dark,
          ),
          if (_showFollowers) ...[
            divider(),
            _buildStatItem(
              icon: Icons.star,
              label: 'Followers',
              value: '$_totalFollowers',
              color: Colors.orange,
              dark: dark,
            ),
          ],
          divider(),
          _buildStatItem(
            icon: Icons.event_available,
            label: 'Bookings',
            value: '$_totalBookings',
            color: Colors.green,
            dark: dark,
          ),
        ],
      ),
    );
  }

  Widget _buildStatItem({
    required IconData icon,
    required String label,
    required String value,
    required Color color,
    required bool dark,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 4),
            Text(
              value,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: color,
              ),
            ),
          ],
        ),
        Text(
          label,
          style: TextStyle(
            fontSize: 10,
            color: dark ? Colors.white60 : Colors.grey[500],
          ),
        ),
      ],
    );
  }

  /// Filters as pill buttons (same look as Date / Month / Year of the
  /// appointment screens).
  Widget _filterPanel(bool dark) {
    final opts = <(String, IconData)>[
      ('All', Icons.list_alt),
      if (_showFollowers) ('Followers', Icons.star_outline),
      ('Bookings', Icons.event_available),
      ('Newest', Icons.fiber_new_outlined),
    ];

    final children = <Widget>[];
    for (var i = 0; i < opts.length; i++) {
      if (i > 0) children.add(const SizedBox(width: 8));
      final o = opts[i];
      children.add(
        _pill(o.$2, o.$1, _selectedFilter == o.$1, dark, () {
          setState(() => _selectedFilter = o.$1);
        }),
      );
    }

    return Row(children: children);
  }

  Widget _pill(
    IconData icon,
    String text,
    bool sel,
    bool dark,
    VoidCallback onTap,
  ) {
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
          decoration: BoxDecoration(
            color: sel
                ? AppTheme.primary
                : (dark ? const Color(0xFF2A2A2A) : Colors.white),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: sel
                  ? AppTheme.primary
                  : (dark ? Colors.grey[800]! : Colors.grey[300]!),
            ),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 15,
                  color: sel
                      ? Colors.white
                      : (dark ? Colors.white70 : Colors.grey[700]),
                ),
                const SizedBox(width: 5),
                Text(
                  text,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: sel ? FontWeight.w600 : FontWeight.w500,
                    color: sel
                        ? Colors.white
                        : (dark ? Colors.white70 : Colors.grey[700]),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _countRow(bool dark, int n) {
    return Row(
      children: [
        Text(
          '$n customer${n > 1 ? 's' : ''}',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: dark ? Colors.white70 : Colors.grey[800],
          ),
        ),
        const Spacer(),
        if (_searchQuery.isNotEmpty)
          Flexible(
            child: Text(
              'Results for "$_searchQuery"',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontStyle: FontStyle.italic,
                color: dark ? Colors.white60 : Colors.grey[600],
              ),
            ),
          ),
      ],
    );
  }

  // ============================================================
  // CUSTOMER CARD (equal size inside a row, coloured top bar)
  // ============================================================
  Widget _buildCustomerCard(Map<String, dynamic> customer) {
    final isDark = context.isDarkMode;
    final name = customer['full_name']?.toString() ?? 'Unknown';
    final email = customer['email']?.toString() ?? '';
    final phone = customer['phone']?.toString() ?? '';
    final avatarUrl = customer['avatar_url']?.toString();
    final bookingCount = (customer['booking_count'] as num?)?.toInt() ?? 0;
    final isCurrentUser = customer['is_current_user'] == true;
    final isFollower = customer['is_follower'] == true;
    final hasBookings = bookingCount > 0;

    final Color accent = (hasBookings && isFollower)
        ? Colors.green
        : hasBookings
        ? Colors.blue.shade400
        : isFollower
        ? Colors.orange
        : (isDark ? Colors.grey.shade700 : Colors.grey.shade400);

    Widget initial() => Center(
      child: Text(
        name.isNotEmpty ? name[0].toUpperCase() : '?',
        style: TextStyle(
          fontSize: 24,
          fontWeight: FontWeight.bold,
          color: AppTheme.primary,
        ),
      ),
    );

    return Card(
      margin: EdgeInsets.zero,
      elevation: 2,
      color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: accent.withValues(alpha: 0.55), width: 1.4),
      ),
      child: InkWell(
        onTap: () => _viewCustomerDetails(customer),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(height: 5, color: accent),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    // Avatar
                    Container(
                      width: 55,
                      height: 55,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: AppTheme.primary.withValues(alpha: 0.1),
                      ),
                      child: avatarUrl != null && avatarUrl.isNotEmpty
                          ? ClipOval(
                              child: CachedNetworkImage(
                                imageUrl: avatarUrl,
                                fit: BoxFit.cover,
                                width: 55,
                                height: 55,
                                placeholder: (context, url) => initial(),
                                errorWidget: (context, url, error) => initial(),
                              ),
                            )
                          : initial(),
                    ),
                    const SizedBox(width: 14),

                    // Customer info
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                    color: isDark
                                        ? Colors.white
                                        : Colors.black87,
                                  ),
                                ),
                              ),
                              if (isCurrentUser)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.blue.withValues(alpha: 0.1),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: const Text(
                                    'You',
                                    style: TextStyle(
                                      fontSize: 10,
                                      color: Colors.blue,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          if (email.isNotEmpty)
                            _infoLine(Icons.email, email, isDark),
                          if (phone.isNotEmpty)
                            _infoLine(Icons.phone, phone, isDark),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: hasBookings
                                      ? Colors.blue.withValues(alpha: 0.1)
                                      : (isDark
                                            ? Colors.grey[800]
                                            : Colors.grey.withValues(
                                                alpha: 0.1,
                                              )),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.event_available,
                                      size: 12,
                                      color: hasBookings
                                          ? Colors.blue
                                          : (isDark
                                                ? Colors.white70
                                                : Colors.grey),
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      '$bookingCount booking${bookingCount != 1 ? 's' : ''}',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: hasBookings
                                            ? Colors.blue
                                            : (isDark
                                                  ? Colors.white70
                                                  : Colors.grey),
                                        fontWeight: hasBookings
                                            ? FontWeight.w500
                                            : FontWeight.normal,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (isFollower && _showFollowers)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.orange.withValues(alpha: 0.1),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.star,
                                        size: 12,
                                        color: Colors.orange.shade700,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        hasBookings
                                            ? 'Follower'
                                            : 'New Follower',
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: Colors.orange.shade700,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),

                    Icon(
                      Icons.chevron_right,
                      color: isDark ? Colors.white30 : Colors.grey[400],
                      size: 24,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _infoLine(IconData icon, String text, bool isDark) {
    return Padding(
      padding: const EdgeInsets.only(top: 1),
      child: Row(
        children: [
          Icon(
            icon,
            size: 14,
            color: isDark ? Colors.white70 : Colors.grey[500],
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                color: isDark ? Colors.white70 : Colors.grey[600],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ============================================================
// CUSTOMER DETAILS SHEET
// ============================================================
class CustomerDetailsSheet extends StatelessWidget {
  final Map<String, dynamic> customer;
  final bool showFollowers; // ✅ Owner = true, barber = false

  const CustomerDetailsSheet({
    super.key,
    required this.customer,
    this.showFollowers = true,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDarkMode;
    final name = customer['full_name']?.toString() ?? 'Unknown';
    final email = customer['email']?.toString() ?? '';
    final phone = customer['phone']?.toString() ?? '';
    final avatarUrl = customer['avatar_url']?.toString();
    final bookingCount = (customer['booking_count'] as num?)?.toInt() ?? 0;
    final isFollower = customer['is_follower'] == true;
    final followedAt = customer['followed_at']?.toString() ?? '';
    final isCurrentUser = customer['is_current_user'] == true;

    return DraggableScrollableSheet(
      initialChildSize: 0.6,
      minChildSize: 0.4,
      maxChildSize: 0.9,
      expand: false,
      builder: (context, scrollController) {
        return Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          ),
          child: Column(
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(
                    color: isDark ? Colors.grey[700] : Colors.grey[300],
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),

              // Profile header
              Row(
                children: [
                  Container(
                    width: 80,
                    height: 80,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: AppTheme.primary.withValues(alpha: 0.1),
                    ),
                    child: avatarUrl != null && avatarUrl.isNotEmpty
                        ? ClipOval(
                            child: CachedNetworkImage(
                              imageUrl: avatarUrl,
                              fit: BoxFit.cover,
                              width: 80,
                              height: 80,
                              errorWidget: (context, url, error) => Center(
                                child: Text(
                                  name.isNotEmpty ? name[0].toUpperCase() : '?',
                                  style: TextStyle(
                                    fontSize: 32,
                                    fontWeight: FontWeight.bold,
                                    color: AppTheme.primary,
                                  ),
                                ),
                              ),
                            ),
                          )
                        : Center(
                            child: Text(
                              name.isNotEmpty ? name[0].toUpperCase() : '?',
                              style: TextStyle(
                                fontSize: 32,
                                fontWeight: FontWeight.bold,
                                color: AppTheme.primary,
                              ),
                            ),
                          ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                name,
                                style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.bold,
                                  color: isDark ? Colors.white : Colors.black87,
                                ),
                              ),
                            ),
                            if (isCurrentUser)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.blue.withValues(alpha: 0.1),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: const Text(
                                  'You',
                                  style: TextStyle(
                                    fontSize: 10,
                                    color: Colors.blue,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        if (email.isNotEmpty)
                          Text(
                            email,
                            style: TextStyle(
                              fontSize: 14,
                              color: isDark ? Colors.white70 : Colors.grey[600],
                            ),
                          ),
                        if (phone.isNotEmpty)
                          Text(
                            phone,
                            style: TextStyle(
                              fontSize: 14,
                              color: isDark ? Colors.white70 : Colors.grey[600],
                            ),
                          ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.blue.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Text(
                                '$bookingCount booking${bookingCount != 1 ? 's' : ''}',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.blue[700],
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            if (isFollower && showFollowers)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.orange.withValues(alpha: 0.1),
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.star,
                                      size: 14,
                                      color: Colors.orange.shade700,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      'Follower',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: Colors.orange.shade700,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                        if (followedAt.isNotEmpty && showFollowers)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              'Followed: ${_formatDate(followedAt)}',
                              style: TextStyle(
                                fontSize: 11,
                                color: isDark
                                    ? Colors.white70
                                    : Colors.grey[500],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),

              const SizedBox(height: 20),
              Divider(
                color: isDark ? Colors.grey[800] : Colors.grey[200],
                height: 1,
              ),

              // Actions
              Expanded(
                child: ListView(
                  controller: scrollController,
                  children: [
                    if (email.isNotEmpty)
                      Material(
                        color: Colors.transparent,
                        child: ListTile(
                          leading: Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: Colors.blue.withValues(alpha: 0.1),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(Icons.email, color: Colors.blue),
                          ),
                          title: Text(
                            'Copy Email',
                            style: TextStyle(
                              color: isDark ? Colors.white : Colors.black87,
                            ),
                          ),
                          subtitle: Text(
                            email,
                            style: TextStyle(
                              color: isDark ? Colors.white60 : Colors.grey[600],
                            ),
                          ),
                          onTap: () => _copy(context, email, 'Email'),
                        ),
                      ),
                    if (phone.isNotEmpty)
                      Material(
                        color: Colors.transparent,
                        child: ListTile(
                          leading: Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: Colors.green.withValues(alpha: 0.1),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(Icons.phone, color: Colors.green),
                          ),
                          title: Text(
                            'Copy Phone Number',
                            style: TextStyle(
                              color: isDark ? Colors.white : Colors.black87,
                            ),
                          ),
                          subtitle: Text(
                            phone,
                            style: TextStyle(
                              color: isDark ? Colors.white60 : Colors.grey[600],
                            ),
                          ),
                          onTap: () => _copy(context, phone, 'Phone number'),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _copy(BuildContext context, String text, String label) async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    try {
      await Clipboard.setData(ClipboardData(text: text));
      navigator.pop();
      messenger.showSnackBar(
        SnackBar(
          content: Text('$label copied'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (e) {
      debugPrint('Copy failed: $e');
      messenger.showSnackBar(
        SnackBar(
          content: Text('Could not copy $label'),
          backgroundColor: Colors.red[700],
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  String _formatDate(String dateStr) {
    try {
      final date = DateTime.parse(dateStr).toLocal();
      final now = DateTime.now();
      final difference = now.difference(date);

      if (difference.inDays < 0) {
        return '${date.day}/${date.month}/${date.year}';
      }

      if (difference.inDays == 0) {
        return 'Today';
      } else if (difference.inDays == 1) {
        return 'Yesterday';
      } else if (difference.inDays < 7) {
        return '${difference.inDays} days ago';
      } else {
        return '${date.day}/${date.month}/${date.year}';
      }
    } catch (e) {
      return dateStr;
    }
  }
}
