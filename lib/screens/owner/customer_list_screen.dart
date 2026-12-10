// Customer list screen for owners and barbers (customer role: own profile)
//  - search + stats + filters scroll together with the cards (one scroll view)
//  - web: scrollbar always visible at the far-right edge of the screen
//  - cards: 1 per row on phones, up to 3 per row on web, all equal size
//  - pull-down refresh
// Uses widgets/appointment_ui.dart (ApptList) for the card grid.

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_application_1/extensions/context_extensions.dart';
import 'package:flutter_application_1/theme/app_theme.dart';
import 'package:flutter_application_1/widgets/appointment_ui.dart';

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

  List<Map<String, dynamic>> _customers = [];
  bool _isLoading = true;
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

  Future<void> _loadData() async {
    if (!mounted) return;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final currentUser = supabase.auth.currentUser;
      if (currentUser == null) {
        if (!mounted) return;
        setState(() {
          _errorMessage = 'Please login to view customers';
          _isLoading = false;
        });
        return;
      }

      // Get salon name if salonId is provided
      if (widget.salonId != null) {
        final salonIdInt = int.tryParse(widget.salonId!);
        if (salonIdInt == null) {
          if (!mounted) return;
          setState(() {
            _errorMessage = 'Invalid salon ID';
            _isLoading = false;
          });
          return;
        }

        final salonResponse = await supabase
            .from('salons')
            .select('name')
            .eq('id', salonIdInt)
            .maybeSingle();

        if (salonResponse != null) {
          final name = salonResponse['name'] as String?;
          if (name != null && name.isNotEmpty) {
            _selectedSalonName = name;
          }
        }
      }

      if (widget.role == 'customer') {
        await _loadCustomerData(currentUser.id);
      } else if (widget.role == 'barber') {
        await _loadBarberCustomers(currentUser.id);
      } else if (widget.role == 'owner') {
        if (widget.salonId != null) {
          await _loadSalonCustomers(widget.salonId!);
        } else {
          if (!mounted) return;
          setState(() {
            _errorMessage = 'No salon selected';
            _isLoading = false;
          });
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Error loading customers: ${e.toString()}';
        _isLoading = false;
      });
    }
  }

  // ============================================================
  // LOAD CUSTOMER DATA (for customer role)
  // ============================================================
  Future<void> _loadCustomerData(String userId) async {
    try {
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

      if (response != null) {
        final bookingsResponse = await supabase
            .from('appointments')
            .select('id')
            .eq('customer_id', userId)
            .eq('status', 'completed');

        if (!mounted) return;
        setState(() {
          _customers = [
            {
              'id': response['id'],
              'full_name': response['full_name'] ?? 'Unknown',
              'email': response['email'] ?? '',
              'phone': response['phone'] ?? '',
              'avatar_url': response['avatar_url'],
              'created_at': response['created_at'],
              'booking_count': bookingsResponse.length,
              'is_current_user': true,
              'is_follower': false,
              'followed_at': null,
            },
          ];
          _totalCustomers = 1;
          _totalBookings = bookingsResponse.length;
          _isLoading = false;
        });
      } else {
        if (!mounted) return;
        setState(() {
          _errorMessage = 'Profile not found';
          _isLoading = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Error loading profile: ${e.toString()}';
        _isLoading = false;
      });
    }
  }

  // ============================================================
  // LOAD BARBER CUSTOMERS
  //  - customers of this barber's completed appointments
  //  - no followers for a barber
  // ============================================================
  Future<void> _loadBarberCustomers(String barberId) async {
    try {
      final salonId = widget.salonId;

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

      // ✅ Salon filter — only the salon passed from the dashboard
      if (salonId != null && salonId.isNotEmpty) {
        final salonIdInt = int.tryParse(salonId);
        if (salonIdInt != null) {
          query = query.eq('salon_id', salonIdInt);
        }
      }

      final response = await query.order(
        'appointment_date',
        ascending: false,
      );

      final Map<String, Map<String, dynamic>> customerMap = {};

      for (var appointment in response) {
        final profile = appointment['profiles'] as Map?;
        if (profile == null) continue;

        final customerId = profile['id'] as String;

        if (!customerMap.containsKey(customerId)) {
          customerMap[customerId] = {
            'id': customerId,
            'full_name': profile['full_name'] ?? 'Unknown',
            'email': profile['email'] ?? '',
            'phone': profile['phone'] ?? '',
            'avatar_url': profile['avatar_url'],
            'created_at': profile['created_at'],
            'booking_count': 0,
            'is_follower': false,
            'followed_at': null,
          };
        }
        customerMap[customerId]!['booking_count'] =
            (customerMap[customerId]!['booking_count'] as int) + 1;
      }

      final customers = customerMap.values.toList()
        ..sort(
          (a, b) =>
              (b['booking_count'] as int).compareTo(a['booking_count'] as int),
        );

      if (!mounted) return;
      setState(() {
        _customers = customers;
        _totalCustomers = customers.length;
        _totalFollowers = 0;
        _totalBookings = customers.fold(
          0,
          (sum, c) => sum + (c['booking_count'] as int),
        );
        _isLoading = false;
      });

      debugPrint('✅ Loaded ${customers.length} customers for barber');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Error loading customers: ${e.toString()}';
        _isLoading = false;
      });
    }
  }

  // ============================================================
  // LOAD SALON CUSTOMERS (for owner) — uses RPC
  // ============================================================
  Future<void> _loadSalonCustomers(String salonId) async {
    try {
      final salonIdInt = int.tryParse(salonId);
      if (salonIdInt == null) {
        if (!mounted) return;
        setState(() {
          _errorMessage = 'Invalid salon ID';
          _isLoading = false;
        });
        return;
      }

      // ✅ Single RPC call — returns all customers with aggregates
      final response = await supabase.rpc(
        'get_salon_customers',
        params: {'p_salon_id': salonIdInt},
      );

      final List<Map<String, dynamic>> customers = [];

      int followerCount = 0;
      int totalBookings = 0;

      for (final row in (response as List)) {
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

      // ✅ Sort: bookings desc → followers first
      customers.sort((a, b) {
        final bookingCompare = (b['booking_count'] as int).compareTo(
          a['booking_count'] as int,
        );
        if (bookingCompare != 0) return bookingCompare;
        if (a['is_follower'] == true && b['is_follower'] == false) return -1;
        if (a['is_follower'] == false && b['is_follower'] == true) return 1;
        return 0;
      });

      if (!mounted) return;
      setState(() {
        _customers = customers;
        _totalCustomers = customers.length;
        _totalFollowers = followerCount;
        _totalBookings = totalBookings;
        _isLoading = false;
      });

      debugPrint('✅ Loaded ${customers.length} customers for salon $salonId');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Error loading customers: ${e.toString()}';
        _isLoading = false;
      });
    }
  }

  // ============================================================
  // FILTER AND SEARCH
  // ============================================================
  List<Map<String, dynamic>> get _filteredCustomers {
    var filtered = List<Map<String, dynamic>>.from(_customers);

    if (_searchQuery.isNotEmpty) {
      filtered = filtered.where((customer) {
        final name = (customer['full_name'] as String?)?.toLowerCase() ?? '';
        final email = (customer['email'] as String?)?.toLowerCase() ?? '';
        final phone = (customer['phone'] as String?)?.toLowerCase() ?? '';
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
        filtered =
            filtered.where((c) => (c['booking_count'] as int) > 0).toList();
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
          crossAxisAlignment:
              isWeb ? CrossAxisAlignment.center : CrossAxisAlignment.start,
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
              ),
          ],
        ),
        backgroundColor: AppTheme.primary,
        foregroundColor: Colors.white,
        elevation: 0,
        centerTitle: isWeb,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.white),
          onPressed: () => Navigator.pop(context),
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
                    CircularProgressIndicator(color: AppTheme.primary),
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
                    onPressed: _loadData,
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
      onRefresh: _loadData,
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
          Icon(Icons.search,
              size: 20, color: dark ? Colors.grey[400] : Colors.grey[500]),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _searchController,
              onChanged: (v) => setState(() => _searchQuery = v.trim()),
              style: TextStyle(
                  fontSize: 14, color: dark ? Colors.white : Colors.black87),
              decoration: InputDecoration(
                hintText: 'Search customers by name, email or phone...',
                hintStyle: TextStyle(
                    fontSize: 14,
                    color: dark ? Colors.grey[500] : Colors.grey[400]),
                border: InputBorder.none,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 14),
              ),
            ),
          ),
          if (_searchQuery.isNotEmpty)
            IconButton(
              icon: Icon(Icons.close,
                  size: 18, color: dark ? Colors.grey[400] : Colors.grey[500]),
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
      children.add(_pill(o.$2, o.$1, _selectedFilter == o.$1, dark, () {
        setState(() => _selectedFilter = o.$1);
      }));
    }

    return Row(children: children);
  }

  Widget _pill(
      IconData icon, String text, bool sel, bool dark, VoidCallback onTap) {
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
                    : (dark ? Colors.grey[800]! : Colors.grey[300]!)),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon,
                    size: 15,
                    color: sel
                        ? Colors.white
                        : (dark ? Colors.white70 : Colors.grey[700])),
                const SizedBox(width: 5),
                Text(text,
                    style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: sel ? FontWeight.w600 : FontWeight.w500,
                        color: sel
                            ? Colors.white
                            : (dark ? Colors.white70 : Colors.grey[700]))),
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
                                errorWidget: (context, url, error) =>
                                    initial(),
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
                                    color:
                                        isDark ? Colors.white : Colors.black87,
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
                                          : Colors.grey
                                              .withValues(alpha: 0.1)),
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
                                      '$bookingCount booking${bookingCount > 1 ? 's' : ''}',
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
                                    color:
                                        Colors.orange.withValues(alpha: 0.1),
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
                                '$bookingCount booking${bookingCount > 1 ? 's' : ''}',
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
                            'Send Email',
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
                          onTap: () {
                            // Implement email
                          },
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
                            'Call Customer',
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
                          onTap: () {
                            // Implement call
                          },
                        ),
                      ),
                    Material(
                      color: Colors.transparent,
                      child: ListTile(
                        leading: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: Colors.orange.withValues(alpha: 0.1),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.history,
                            color: Colors.orange,
                          ),
                        ),
                        title: Text(
                          'Booking History',
                          style: TextStyle(
                            color: isDark ? Colors.white : Colors.black87,
                          ),
                        ),
                        subtitle: Text(
                          'View all bookings',
                          style: TextStyle(
                            color: isDark ? Colors.white60 : Colors.grey[600],
                          ),
                        ),
                        onTap: () {
                          Navigator.pop(context);
                        },
                      ),
                    ),
                    Material(
                      color: Colors.transparent,
                      child: ListTile(
                        leading: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: Colors.purple.withValues(alpha: 0.1),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(Icons.star, color: Colors.purple),
                        ),
                        title: Text(
                          'Reviews',
                          style: TextStyle(
                            color: isDark ? Colors.white : Colors.black87,
                          ),
                        ),
                        subtitle: Text(
                          'View customer reviews',
                          style: TextStyle(
                            color: isDark ? Colors.white60 : Colors.grey[600],
                          ),
                        ),
                        onTap: () {
                          Navigator.pop(context);
                        },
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

  String _formatDate(String dateStr) {
    try {
      final date = DateTime.parse(dateStr);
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