// lib/screens/customer/customer_history_screen.dart
//  - History / Stats tabs sit in the body (not in the AppBar)
//  - search + status + period filters scroll together with the cards
//  - web: scrollbar always visible at the far-right edge of the screen
//  - cards: 1 per row on phones, up to 3 per row on web, all equal size
// Uses widgets/appointment_ui.dart (ApptList) for the card grid.

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:intl/intl.dart';
import 'package:flutter_application_1/theme/app_theme.dart';
import 'package:flutter_application_1/extensions/context_extensions.dart';
import 'package:flutter_application_1/services/timezone_service.dart';
import 'package:flutter_application_1/services/currency_service.dart';
import 'package:flutter_application_1/services/currency_settings_service.dart';
import 'package:flutter_application_1/widgets/appointment_ui.dart';

class CustomerHistoryScreen extends StatefulWidget {
  const CustomerHistoryScreen({super.key});

  @override
  State<CustomerHistoryScreen> createState() => _CustomerHistoryScreenState();
}

class _CustomerHistoryScreenState extends State<CustomerHistoryScreen>
    with SingleTickerProviderStateMixin {
  final supabase = Supabase.instance.client;
  final CurrencyService _currencyService = CurrencyService.instance;
  final CurrencySettingsService _currencySettings =
      CurrencySettingsService.instance;

  // ✅ Default salon timezone
  static const String _kDefaultSalonTimezone = 'Asia/Colombo';
  static const String _kDefaultCurrency = 'LKR';

  // max content width on web (header + cards are centered inside this)
  static const double _kMaxContentWidth = 1300;

  List<Map<String, dynamic>> _history = [];
  bool _isLoading = true;
  String? _errorMessage;
  String _searchQuery = '';
  final TextEditingController _searchCtrl = TextEditingController();

  // Filter options
  String _selectedFilter = 'All';
  String _selectedPeriod = 'All';

  // Tab controller
  late TabController _tabController;

  // Stats
  int _totalBookings = 0;
  int _completedCount = 0;
  int _cancelledCount = 0;
  int _noShowCount = 0;

  // ✅ double (was int — precision loss)
  double _totalSpent = 0.0;
  // completed bookings that could not be added to the total (no rate)
  int _spentSkipped = 0;

  // newest load wins (period taps / pull-to-refresh can overlap)
  int _loadSeq = 0;

  // ✅ User currency for display conversion
  String _userCurrencyCode = _kDefaultCurrency;

  // ✅ Salon timezone (for date/time conversions)
  final String _salonTimezone = _kDefaultSalonTimezone;

  // Scroll controller of the Stats tab (the History tab's is inside ApptList)
  final ScrollController _statsScroll = ScrollController();

  /// "Today" in a given business timezone (each booking uses its own).
  DateTime _todayIn(String tz) {
    try {
      final now = TimezoneService.getNowInTimezone(
        tz.isNotEmpty ? tz : _kDefaultSalonTimezone,
      );
      return DateTime(now.year, now.month, now.day);
    } catch (_) {
      final now = DateTime.now();
      return DateTime(now.year, now.month, now.day);
    }
  }

  // ============================================================
  // ✅ TIMEZONE HELPERS
  // ============================================================
  String _utcToSalonTime(
    String utcTime, {
    DateTime? appointmentDate,
    String? overrideTimezone,
  }) {
    if (utcTime.isEmpty) return '--:--';
    try {
      final tz = (overrideTimezone != null && overrideTimezone.isNotEmpty)
          ? overrideTimezone
          : (_salonTimezone.isNotEmpty
                ? _salonTimezone
                : _kDefaultSalonTimezone);

      if (appointmentDate != null) {
        return TimezoneService.utcToLocalTimeForDateWithTimezone(
          utcTime,
          appointmentDate,
          tz,
        );
      }
      return TimezoneService.utcToLocalTimeForDateWithTimezone(
        utcTime,
        DateTime(2024, 1, 1),
        tz,
      );
    } catch (e) {
      debugPrint('❌ Error converting UTC to salon time: $e');
      return utcTime;
    }
  }

  /// ✅ Currency format helper (salon currency)
  String _formatPrice(dynamic price, String? currencyCode) {
    return _currencyService.format(
      price: price,
      currencyCode: currencyCode ?? _kDefaultCurrency,
    );
  }

  /// ✅ User currency format helper (approx)
  String _formatUserPrice(dynamic price) {
    return _currencyService.format(
      price: price,
      currencyCode: _userCurrencyCode,
    );
  }

  /// ✅ Check if approx display applies
  bool _showApprox(String salonCurrencyCode, double? exchangeRate) {
    return exchangeRate != null &&
        exchangeRate > 0 &&
        salonCurrencyCode != _userCurrencyCode;
  }

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    // the body shows the open tab: rebuild when the tab changes
    _tabController.addListener(() {
      if (mounted && !_tabController.indexIsChanging) setState(() {});
    });
    _loadHistory();
  }

  @override
  void dispose() {
    _tabController.dispose();
    _statsScroll.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  // ============================================================
  // ✅ LOAD HISTORY
  // ============================================================
  Future<void> _loadHistory({bool showLoader = true}) async {
    if (!mounted) return;
    final int seq = ++_loadSeq;
    bool stale() => !mounted || seq != _loadSeq;
    // pull-to-refresh keeps the list on screen
    final bool hadData = !showLoader && _history.isNotEmpty;
    if (showLoader || !hadData) {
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
          _errorMessage = 'Please login to view your history';
          _isLoading = false;
        });
        return;
      }

      try {
        _userCurrencyCode = await _currencySettings.getUserCurrency();
      } catch (e) {
        debugPrint('⚠️ Failed to load user currency: $e');
        _userCurrencyCode = _kDefaultCurrency;
      }

      if (stale()) return;

      final roleResponse = await supabase
          .from('roles')
          .select('id')
          .eq('name', 'customer')
          .maybeSingle();

      if (stale()) return;
      if (roleResponse == null) {
        setState(() {
          _errorMessage = 'Could not load your account. Please try again.';
          _isLoading = false;
        });
        return;
      }

      final customerRoleId = roleResponse['id'];

      final roleCheck = await supabase
          .from('user_roles')
          .select('status')
          .eq('user_id', currentUser.id)
          .eq('role_id', customerRoleId)
          .maybeSingle();

      if (stale()) return;

      if (roleCheck == null || roleCheck['status'] != 'active') {
        setState(() {
          _errorMessage = 'Your account is not active. Please contact support.';
          _isLoading = false;
        });
        return;
      }

      // ✅ Build date filter using SALON timezone
      String? startDate;
      final salonNow = DateTime.now(); // the customer's own calendar

      switch (_selectedPeriod) {
        case 'This Month':
          startDate = DateFormat(
            'yyyy-MM-dd',
          ).format(DateTime(salonNow.year, salonNow.month, 1));
          break;
        case 'Last 3 Months':
          startDate = DateFormat(
            'yyyy-MM-dd',
          ).format(salonNow.subtract(const Duration(days: 90)));
          break;
        case 'This Year':
          startDate = DateFormat(
            'yyyy-MM-dd',
          ).format(DateTime(salonNow.year, 1, 1));
          break;
        default:
          startDate = null;
      }

      var query = supabase
          .from('appointments')
          .select('''
            id,
            booking_number,
            appointment_date,
            start_time,
            end_time,
            status,
            price,
            currency_code,
            exchange_rate_at_booking,
            original_price,
            discount_amount,
            extra_charge,
            extra_charge_note,
            salon_id,
            barber_id,
            cancel_reason,
            created_at,
            updated_at,
            salons!inner (
              id,
              name,
              logo_url,
              currency_code,
              timezone
            ),
            profiles!appointments_barber_id_fkey (
              full_name
            ),
            appointment_services (
              id,
              service_id,
              variant_id,
              service_name,
              variant_label,
              duration,
              original_price,
              discount_amount,
              final_price
            )
          ''')
          .eq('customer_id', currentUser.id)
          .inFilter('status', ['completed', 'cancelled', 'no_show']);

      if (startDate != null) {
        query = query.gte('appointment_date', startDate);
      }

      final response = await query.order('appointment_date', ascending: false);

      if (stale()) return;

      final List<Map<String, dynamic>> historyList = [];

      int totalBookings = 0;
      int completedCount = 0;
      int cancelledCount = 0;
      int noShowCount = 0;
      double totalSpent = 0.0;
      int spentSkipped = 0;

      for (var item in response) {
        final salon = item['salons'] as Map?;
        final barber = item['profiles'] as Map?;

        final status = item['status'] as String? ?? 'pending';
        final dateStr = item['appointment_date']?.toString() ?? '';

        final salonTz = salon?['timezone']?.toString();
        final effectiveTz = (salonTz != null && salonTz.isNotEmpty)
            ? salonTz
            : _salonTimezone;

        double price = (item['price'] as num?)?.toDouble() ?? 0.0;
        final servicesList = (item['appointment_services'] as List?) ?? [];
        if (price <= 0 && servicesList.isNotEmpty) {
          price = servicesList.fold<double>(
            0.0,
            (acc, s) => acc + ((s['final_price'] as num?)?.toDouble() ?? 0.0),
          );
        }

        final aptCurrencyCode =
            item['currency_code']?.toString() ??
            salon?['currency_code']?.toString() ??
            _kDefaultCurrency;

        final exchangeRate = (item['exchange_rate_at_booking'] as num?)
            ?.toDouble();

        String serviceName = 'Unknown Service';
        int totalDuration = 30;
        if (servicesList.isNotEmpty) {
          final names = servicesList
              .map((s) => s['service_name']?.toString() ?? 'Service')
              .toList();
          serviceName = names.length == 1
              ? names.first
              : '${names.first} +${names.length - 1} more';
          totalDuration = servicesList.fold<int>(
            0,
            (acc, s) => acc + ((s['duration'] as num?)?.toInt() ?? 30),
          );
        }

        DateTime? aptDate;
        try {
          aptDate = DateTime.parse(dateStr);
        } catch (_) {}

        final localStart = _utcToSalonTime(
          item['start_time'] as String? ?? '',
          appointmentDate: aptDate,
          overrideTimezone: effectiveTz,
        );
        final localEnd = _utcToSalonTime(
          item['end_time'] as String? ?? '',
          appointmentDate: aptDate,
          overrideTimezone: effectiveTz,
        );

        final isPast =
            aptDate != null && aptDate.isBefore(_todayIn(effectiveTz));

        historyList.add({
          'id': item['id'],
          'booking_number': item['booking_number'],
          'service_name': serviceName,
          'services': servicesList,
          'salon_name': salon?['name']?.toString() ?? 'Unknown Business',
          'salon_logo': salon?['logo_url']?.toString(),
          'currency_code': aptCurrencyCode,
          'exchange_rate_at_booking': exchangeRate,
          'salon_timezone': effectiveTz,
          'barber_name': barber?['full_name']?.toString() ?? 'Unknown Employee',
          'appointment_date': dateStr,
          'start_time': localStart,
          'end_time': localEnd,
          'status': status,
          'price': price,
          'original_price': item['original_price'],
          'discount_amount': item['discount_amount'],
          'extra_charge': item['extra_charge'],
          'extra_charge_note': item['extra_charge_note'],
          'duration': totalDuration,
          'cancel_reason': item['cancel_reason'],
          'created_at': item['created_at'],
          'updated_at': item['updated_at'],
          'display_date': _formatDisplayDate(dateStr, effectiveTz),
          'is_past': isPast,
        });

        totalBookings++;

        // ✅ Multi-currency total spent (only completed bookings)
        if (status == 'completed') {
          if (aptCurrencyCode == _userCurrencyCode) {
            totalSpent += price;
          } else if (exchangeRate != null && exchangeRate > 0) {
            totalSpent += price * exchangeRate;
          } else {
            spentSkipped++;
            debugPrint(
              '⚠️ Skipping booking ${item['id']} in totalSpent: '
              '$aptCurrencyCode → $_userCurrencyCode, no rate',
            );
          }
        }

        switch (status) {
          case 'completed':
            completedCount++;
            break;
          case 'cancelled':
            cancelledCount++;
            break;
          case 'no_show':
            noShowCount++;
            break;
        }
      }

      if (stale()) return;
      setState(() {
        _spentSkipped = spentSkipped;
        _history = historyList;
        _totalBookings = totalBookings;
        _completedCount = completedCount;
        _cancelledCount = cancelledCount;
        _noShowCount = noShowCount;
        _totalSpent = totalSpent;
        _isLoading = false;
      });

      debugPrint(
        '✅ Loaded ${historyList.length} history records — '
        'totalSpent: ${_totalSpent.toStringAsFixed(2)} $_userCurrencyCode',
      );
    } catch (e) {
      debugPrint('❌ Error loading history: $e');
      if (stale()) return;
      if (hadData) {
        // refresh failed: keep the old list, just tell the customer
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
            'Could not load your history.\nPlease check your connection and try again.';
        _isLoading = false;
      });
    }
  }

  // ============================================================
  // ✅ FORMAT DISPLAY DATE — uses SALON today
  // ============================================================
  String _formatDisplayDate(String dateStr, String tz) {
    try {
      final date = DateTime.parse(dateStr);
      final salonToday = _todayIn(tz);

      if (date.year == salonToday.year &&
          date.month == salonToday.month &&
          date.day == salonToday.day) {
        return 'Today';
      }

      final yesterday = salonToday.subtract(const Duration(days: 1));
      if (date.year == yesterday.year &&
          date.month == yesterday.month &&
          date.day == yesterday.day) {
        return 'Yesterday';
      }

      return DateFormat('MMM dd, yyyy').format(date);
    } catch (e) {
      return dateStr;
    }
  }

  // ============================================================
  // FILTER DATA
  // ============================================================
  List<Map<String, dynamic>> get _filteredHistory {
    var filtered = List<Map<String, dynamic>>.from(_history);

    if (_searchQuery.isNotEmpty) {
      filtered = filtered.where((item) {
        final serviceName =
            (item['service_name'] as String?)?.toLowerCase() ?? '';
        final salonName = (item['salon_name'] as String?)?.toLowerCase() ?? '';
        final barberName =
            (item['barber_name'] as String?)?.toLowerCase() ?? '';
        final bookingNumber =
            item['booking_number']?.toString().toLowerCase() ?? '';
        final query = _searchQuery.toLowerCase();
        return serviceName.contains(query) ||
            salonName.contains(query) ||
            barberName.contains(query) ||
            bookingNumber.contains(query);
      }).toList();
    }

    if (_selectedFilter != 'All') {
      filtered = filtered.where((item) {
        final status = item['status'] as String? ?? '';
        return status.toLowerCase() ==
            _selectedFilter.toLowerCase().replaceAll(' ', '_');
      }).toList();
    }

    return filtered;
  }

  // ============================================================
  // VIEW BOOKING DETAILS
  // ============================================================
  void _viewBookingDetails(Map<String, dynamic> booking) {
    final isDark = context.isDarkMode;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      constraints: const BoxConstraints(maxWidth: 640),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => _BookingDetailsSheet(
        booking: booking,
        userCurrencyCode: _userCurrencyCode,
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
        title: const Text(
          'My History',
          style: TextStyle(
            fontSize: 20,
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
        // ✅ History / Stats tabs moved into the body (see _tabBar)
      ),
      body: _isLoading
          ? Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  CircularProgressIndicator(color: AppTheme.primary),
                  const SizedBox(height: 16),
                  Text(
                    'Loading history...',
                    style: TextStyle(
                      color: isDark ? Colors.white60 : Colors.black87,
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
              onPressed: () => _loadHistory(),
            )
          : (_tabController.index == 0
                ? _historyView(isDark, isWeb)
                : _statsView(isDark, isWeb)),
    );
  }

  // ============================================================
  // HEADER: search + filters + tabs (scrolls with the content)
  // ============================================================
  Widget _header(bool dark, double side) {
    return Padding(
      padding: EdgeInsets.fromLTRB(side, 12, side, 0),
      child: Column(
        children: [
          _searchBox(dark),
          const SizedBox(height: 10),
          _filterPanel(dark),
          const SizedBox(height: 10),
          _tabBar(dark),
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
              controller: _searchCtrl,
              onChanged: (v) => setState(() => _searchQuery = v.trim()),
              style: TextStyle(
                fontSize: 14,
                color: dark ? Colors.white : Colors.black87,
              ),
              decoration: InputDecoration(
                hintText: 'Search by service, business, employee...',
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
                _searchCtrl.clear();
                setState(() => _searchQuery = '');
              },
            ),
        ],
      ),
    );
  }

  /// Status + Period filters as pill buttons (same look as the
  /// Date / Month / Year buttons of the appointment screens).
  Widget _filterPanel(bool dark) {
    const statuses = <(String, String, IconData)>[
      ('All', 'All', Icons.list_alt),
      ('Completed', 'Completed', Icons.check_circle_outline),
      ('Cancelled', 'Cancelled', Icons.cancel_outlined),
      ('No Show', 'No Show', Icons.person_off_outlined),
    ];
    const periods = <(String, String, IconData)>[
      ('All', 'All time', Icons.all_inclusive),
      ('This Month', 'This Month', Icons.calendar_month),
      ('Last 3 Months', '3 Months', Icons.date_range),
      ('This Year', 'This Year', Icons.event_note),
    ];

    Widget label(String t, IconData i) => Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Icon(i, size: 14, color: AppTheme.primary),
          const SizedBox(width: 6),
          Text(
            t,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: dark ? Colors.white70 : Colors.grey[800],
            ),
          ),
        ],
      ),
    );

    Widget pillRow(
      List<(String, String, IconData)> opts,
      String selected,
      void Function(String) onPick,
    ) {
      final children = <Widget>[];
      for (var i = 0; i < opts.length; i++) {
        if (i > 0) children.add(const SizedBox(width: 8));
        final o = opts[i];
        children.add(
          _pill(o.$3, o.$2, selected == o.$1, dark, () => onPick(o.$1)),
        );
      }
      return Row(children: children);
    }

    return Container(
      padding: const EdgeInsets.all(12),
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
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          label('Status', Icons.flag_outlined),
          pillRow(statuses, _selectedFilter, (v) {
            if (_selectedFilter == v) return;
            setState(() => _selectedFilter = v);
          }),
          const SizedBox(height: 12),
          label('Period', Icons.schedule),
          pillRow(periods, _selectedPeriod, (v) {
            if (_selectedPeriod == v) return;
            setState(() => _selectedPeriod = v);
            _loadHistory();
          }),
        ],
      ),
    );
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

  Widget _tabBar(bool dark) {
    Tab t(IconData i, String s) => Tab(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [Icon(i, size: 16), const SizedBox(width: 6), Text(s)],
      ),
    );
    return Container(
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF1E1E1E) : Colors.white,
        borderRadius: BorderRadius.circular(12),
      ),
      child: TabBar(
        controller: _tabController,
        labelColor: AppTheme.primary,
        unselectedLabelColor: dark ? Colors.white60 : Colors.grey[600],
        indicatorColor: AppTheme.primary,
        indicatorWeight: 3,
        labelStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        unselectedLabelStyle: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.normal,
        ),
        tabs: [
          t(Icons.history, 'History (${_filteredHistory.length})'),
          t(Icons.bar_chart_rounded, 'Stats'),
        ],
      ),
    );
  }

  // ============================================================
  // HISTORY TAB: ONE scroll view (header + card grid)
  // ============================================================
  Widget _historyView(bool dark, bool isWeb) {
    return ApptList(
      header: _header(dark, isWeb ? 20.0 : 12.0),
      maxContentWidth: _kMaxContentWidth,
      items: _filteredHistory,
      isDark: dark,
      onRefresh: () => _loadHistory(showLoader: false),
      emptyText: _searchQuery.isNotEmpty
          ? 'No history found matching "$_searchQuery"'
          : 'No booking history yet',
      emptySub: 'Your past bookings will appear here',
      cardBuilder: (b) => _buildHistoryCard(b),
    );
  }

  // ============================================================
  // ✅ HISTORY CARD — salon currency + user approx
  // ============================================================
  Widget _buildHistoryCard(Map<String, dynamic> booking) {
    final isDark = context.isDarkMode;
    final status = booking['status'] as String? ?? 'pending';
    final isCompleted = status == 'completed';
    final isCancelled = status == 'cancelled';
    final isNoShow = status == 'no_show';

    Color statusColor;
    String statusLabel;
    IconData statusIcon;

    if (isCompleted) {
      statusColor = Colors.green;
      statusLabel = 'Completed';
      statusIcon = Icons.check_circle;
    } else if (isCancelled) {
      statusColor = Colors.red;
      statusLabel = 'Cancelled';
      statusIcon = Icons.cancel;
    } else if (isNoShow) {
      statusColor = Colors.orange;
      statusLabel = 'No Show';
      statusIcon = Icons.person_off;
    } else {
      statusColor = Colors.grey;
      statusLabel = 'Unknown';
      statusIcon = Icons.help;
    }

    final serviceName =
        booking['service_name']?.toString() ?? 'Unknown Service';
    final salonName = booking['salon_name']?.toString() ?? 'Unknown Business';
    final barberName = booking['barber_name']?.toString() ?? 'Unknown Employee';
    final displayDate = booking['display_date']?.toString() ?? '';
    final price = booking['price'] as double? ?? 0;
    final duration = booking['duration'] as int? ?? 30;
    final bookingNumber = booking['booking_number']?.toString() ?? '';
    final currencyCode =
        booking['currency_code']?.toString() ?? _kDefaultCurrency;
    final exchangeRate = (booking['exchange_rate_at_booking'] as num?)
        ?.toDouble();

    final showApprox = _showApprox(currencyCode, exchangeRate);
    final userAmount = showApprox ? price * exchangeRate! : null;

    return Card(
      margin: EdgeInsets.zero,
      elevation: 2,
      color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: statusColor.withValues(alpha: 0.55),
          width: 1.4,
        ),
      ),
      child: InkWell(
        onTap: () => _viewBookingDetails(booking),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(height: 5, color: statusColor),
            Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Header
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: statusColor.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(statusIcon, size: 14, color: statusColor),
                            const SizedBox(width: 4),
                            Text(
                              statusLabel,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: statusColor,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Spacer(),
                      Text(
                        displayDate,
                        style: TextStyle(
                          fontSize: 12,
                          color: isDark ? Colors.white60 : Colors.grey[600],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  // Service & Salon
                  Row(
                    children: [
                      Container(
                        width: 50,
                        height: 50,
                        decoration: BoxDecoration(
                          color: AppTheme.primary.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(12),
                          image: booking['salon_logo'] != null
                              ? DecorationImage(
                                  image: NetworkImage(
                                    booking['salon_logo'].toString(),
                                  ),
                                  fit: BoxFit.cover,
                                  onError: (_, _) {},
                                )
                              : null,
                        ),
                        child: booking['salon_logo'] == null
                            ? Center(
                                child: Text(
                                  salonName.isNotEmpty
                                      ? salonName[0].toUpperCase()
                                      : 'S',
                                  style: const TextStyle(
                                    fontSize: 22,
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
                              serviceName,
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: isDark ? Colors.white : Colors.black87,
                              ),
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                            ),
                            Text(
                              salonName,
                              style: TextStyle(
                                fontSize: 13,
                                color: isDark
                                    ? Colors.white60
                                    : Colors.grey[600],
                              ),
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                            ),
                            Row(
                              children: [
                                Icon(
                                  Icons.person,
                                  size: 12,
                                  color: isDark
                                      ? Colors.white70
                                      : Colors.grey[500],
                                ),
                                const SizedBox(width: 4),
                                Flexible(
                                  child: Text(
                                    barberName,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: isDark
                                          ? Colors.white70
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
                  const SizedBox(height: 12),

                  // Details
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.green.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.attach_money,
                              size: 14,
                              color: Colors.green,
                            ),
                            const SizedBox(width: 4),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _formatPrice(price, currencyCode),
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.green,
                                  ),
                                ),
                                if (showApprox && userAmount != null)
                                  Text(
                                    '≈ ${_formatUserPrice(userAmount)}',
                                    style: TextStyle(
                                      fontSize: 9,
                                      fontStyle: FontStyle.italic,
                                      color: isDark
                                          ? Colors.white60
                                          : Colors.grey[600],
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.blue.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.timer,
                              size: 14,
                              color: Colors.blue,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              '$duration min',
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: Colors.blue,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Spacer(),
                      if (bookingNumber.isNotEmpty)
                        Flexible(
                          child: Text(
                            '#$bookingNumber',
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: isDark ? Colors.white70 : Colors.grey[500],
                            ),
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
    );
  }

  // ============================================================
  // STATS TAB: ONE scroll view (header + stats)
  // ============================================================
  Widget _statsView(bool dark, bool isWeb) {
    final side = isWeb ? 20.0 : 12.0;

    Widget scroller = SingleChildScrollView(
      controller: _statsScroll,
      physics: const AlwaysScrollableScrollPhysics(),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _kMaxContentWidth),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _header(dark, side),
              Padding(
                padding: EdgeInsets.fromLTRB(side, 6, side, 32),
                child: _statsBody(dark, isWeb),
              ),
            ],
          ),
        ),
      ),
    );

    // web: scrollbar always visible, at the far-right edge of the screen
    if (isWeb) {
      scroller = Scrollbar(
        controller: _statsScroll,
        thumbVisibility: true,
        trackVisibility: true,
        thickness: 8.0,
        radius: const Radius.circular(10),
        scrollbarOrientation: ScrollbarOrientation.right,
        child: scroller,
      );
    }

    return RefreshIndicator(
      onRefresh: () => _loadHistory(showLoader: false),
      color: AppTheme.primary,
      child: scroller,
    );
  }

  Widget _statsBody(bool isDark, bool isWeb) {
    final topRow = Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: _buildStatCard(
            title: 'Total Bookings',
            value: '$_totalBookings',
            icon: Icons.calendar_today,
            color: Colors.blue,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _buildStatCard(
            title: 'Total Spent',
            value: _formatUserPrice(_totalSpent),
            icon: Icons.attach_money,
            color: Colors.green,
            subtitle: _spentSkipped > 0
                ? 'in $_userCurrencyCode • excludes $_spentSkipped without a rate'
                : (_userCurrencyCode != _kDefaultCurrency
                      ? 'in $_userCurrencyCode'
                      : null),
          ),
        ),
      ],
    );

    return Column(
      children: [
        IntrinsicHeight(child: topRow),
        const SizedBox(height: 12),
        if (isWeb)
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: _distributionCard(isDark)),
                const SizedBox(width: 12),
                Expanded(child: _recentCard(isDark)),
              ],
            ),
          )
        else ...[
          _distributionCard(isDark),
          const SizedBox(height: 12),
          _recentCard(isDark),
        ],
      ],
    );
  }

  Widget _distributionCard(bool isDark) {
    return Card(
      margin: EdgeInsets.zero,
      elevation: 2,
      color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Status Distribution',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: isDark ? Colors.white : Colors.black87,
              ),
            ),
            const SizedBox(height: 16),
            _buildStatusBar(
              label: 'Completed',
              count: _completedCount,
              total: _totalBookings,
              color: Colors.green,
            ),
            const SizedBox(height: 8),
            _buildStatusBar(
              label: 'Cancelled',
              count: _cancelledCount,
              total: _totalBookings,
              color: Colors.red,
            ),
            const SizedBox(height: 8),
            _buildStatusBar(
              label: 'No Show',
              count: _noShowCount,
              total: _totalBookings,
              color: Colors.orange,
            ),
          ],
        ),
      ),
    );
  }

  Widget _recentCard(bool isDark) {
    return Card(
      margin: EdgeInsets.zero,
      elevation: 2,
      color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Recent Activity',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: isDark ? Colors.white : Colors.black87,
              ),
            ),
            const SizedBox(height: 12),
            if (_history.isEmpty)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text(
                    'No activity yet',
                    style: TextStyle(
                      color: isDark ? Colors.white70 : Colors.grey,
                    ),
                  ),
                ),
              )
            else
              ..._history.take(5).map((booking) {
                final status = booking['status'] as String? ?? 'pending';
                final service = booking['service_name']?.toString() ?? '';
                final date = booking['display_date']?.toString() ?? '';

                Color statusColor;
                String statusLabel;

                switch (status) {
                  case 'completed':
                    statusColor = Colors.green;
                    statusLabel = 'Completed';
                    break;
                  case 'cancelled':
                    statusColor = Colors.red;
                    statusLabel = 'Cancelled';
                    break;
                  case 'no_show':
                    statusColor = Colors.orange;
                    statusLabel = 'No Show';
                    break;
                  default:
                    statusColor = Colors.grey;
                    statusLabel = status;
                }

                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: statusColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              service,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                                color: isDark ? Colors.white : Colors.black87,
                              ),
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                            ),
                            Text(
                              date,
                              style: TextStyle(
                                fontSize: 12,
                                color: isDark
                                    ? Colors.white60
                                    : Colors.grey[500],
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: statusColor.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          statusLabel,
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: statusColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }

  Widget _buildStatCard({
    required String title,
    required String value,
    required IconData icon,
    required Color color,
    String? subtitle,
  }) {
    final isDark = context.isDarkMode;

    return Card(
      margin: EdgeInsets.zero,
      elevation: 2,
      color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: color, size: 28),
            const SizedBox(height: 8),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                value,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  color: color,
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              title,
              style: TextStyle(
                fontSize: 12,
                color: isDark ? Colors.white60 : Colors.grey[600],
              ),
              textAlign: TextAlign.center,
            ),
            if (subtitle != null)
              Text(
                subtitle,
                style: TextStyle(
                  fontSize: 10,
                  fontStyle: FontStyle.italic,
                  color: isDark ? Colors.white60 : Colors.grey[500],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusBar({
    required String label,
    required int count,
    required int total,
    required Color color,
  }) {
    final isDark = context.isDarkMode;
    final percentage = total > 0 ? (count / total * 100) : 0.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: isDark ? Colors.white : Colors.black87,
              ),
            ),
            Text(
              '$count (${percentage.toStringAsFixed(1)}%)',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: color,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Container(
          height: 8,
          decoration: BoxDecoration(
            color: isDark ? Colors.grey[800] : Colors.grey[200],
            borderRadius: BorderRadius.circular(4),
          ),
          child: FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: (percentage / 100).clamp(0.0, 1.0),
            child: Container(
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// ============================================================
// BOOKING DETAILS SHEET — uses salon currency + user approx
// ============================================================
class _BookingDetailsSheet extends StatelessWidget {
  final Map<String, dynamic> booking;
  final String userCurrencyCode;

  const _BookingDetailsSheet({
    required this.booking,
    required this.userCurrencyCode,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDarkMode;

    final currencyService = CurrencyService.instance;

    final serviceName = booking['service_name']?.toString() ?? 'Unknown';
    final salonName = booking['salon_name']?.toString() ?? 'Unknown';
    final barberName = booking['barber_name']?.toString() ?? 'Unknown';
    final bookingNumber = booking['booking_number']?.toString() ?? '';
    final startTime = booking['start_time']?.toString() ?? '';
    final endTime = booking['end_time']?.toString() ?? '';
    final price = booking['price'] as double? ?? 0;
    final duration = booking['duration'] as int? ?? 30;
    final status = booking['status'] as String? ?? 'pending';
    final cancelReason = booking['cancel_reason']?.toString();
    final displayDate = booking['display_date']?.toString() ?? '';
    final extraCharge = (booking['extra_charge'] as num?)?.toDouble() ?? 0;
    final extraNote = booking['extra_charge_note']?.toString();
    final discountAmount =
        (booking['discount_amount'] as num?)?.toDouble() ?? 0;
    final services = (booking['services'] as List?) ?? [];
    final currencyCode = booking['currency_code']?.toString() ?? 'LKR';
    final exchangeRate = (booking['exchange_rate_at_booking'] as num?)
        ?.toDouble();

    final showApprox =
        exchangeRate != null &&
        exchangeRate > 0 &&
        currencyCode != userCurrencyCode;

    String formatPrice(dynamic value) {
      return currencyService.format(price: value, currencyCode: currencyCode);
    }

    String formatUserPrice(dynamic value) {
      return currencyService.format(
        price: value,
        currencyCode: userCurrencyCode,
      );
    }

    Color statusColor;
    String statusLabel;

    switch (status) {
      case 'completed':
        statusColor = Colors.green;
        statusLabel = 'Completed';
        break;
      case 'cancelled':
        statusColor = Colors.red;
        statusLabel = 'Cancelled';
        break;
      case 'no_show':
        statusColor = Colors.orange;
        statusLabel = 'No Show';
        break;
      default:
        statusColor = Colors.grey;
        statusLabel = status;
    }

    return DraggableScrollableSheet(
      initialChildSize: 0.7,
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

              // Header
              Row(
                children: [
                  Container(
                    width: 60,
                    height: 60,
                    decoration: BoxDecoration(
                      color: AppTheme.primary.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(16),
                      image: booking['salon_logo'] != null
                          ? DecorationImage(
                              image: NetworkImage(
                                booking['salon_logo'].toString(),
                              ),
                              fit: BoxFit.cover,
                              onError: (_, _) {},
                            )
                          : null,
                    ),
                    child: booking['salon_logo'] == null
                        ? Center(
                            child: Text(
                              salonName.isNotEmpty
                                  ? salonName[0].toUpperCase()
                                  : 'S',
                              style: const TextStyle(
                                fontSize: 24,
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
                          salonName,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: isDark ? Colors.white : Colors.black87,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          serviceName,
                          style: TextStyle(
                            fontSize: 14,
                            color: isDark ? Colors.white60 : Colors.grey[600],
                          ),
                          overflow: TextOverflow.ellipsis,
                          maxLines: 2,
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: statusColor.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Text(
                                statusLabel,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: statusColor,
                                ),
                              ),
                            ),
                            if (bookingNumber.isNotEmpty) ...[
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  '#$bookingNumber',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: isDark
                                        ? Colors.white70
                                        : Colors.grey[500],
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),

              const SizedBox(height: 20),
              const Divider(),

              Expanded(
                child: ListView(
                  controller: scrollController,
                  children: [
                    _buildDetailRow(
                      context,
                      icon: Icons.calendar_today,
                      label: 'Date',
                      value: displayDate,
                    ),
                    _buildDetailRow(
                      context,
                      icon: Icons.access_time,
                      label: 'Time',
                      value: '$startTime - $endTime',
                    ),
                    _buildDetailRow(
                      context,
                      icon: Icons.person,
                      label: 'Employee',
                      value: barberName,
                    ),
                    _buildDetailRow(
                      context,
                      icon: Icons.timer,
                      label: 'Duration',
                      value: '$duration minutes',
                    ),

                    if (services.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.only(top: 12, bottom: 8),
                        child: Text(
                          'Services (${services.length})',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                            color: isDark ? Colors.white : Colors.black87,
                          ),
                        ),
                      ),
                      ...services.map((s) {
                        final sName =
                            s['service_name']?.toString() ?? 'Service';
                        final sDuration =
                            (s['duration'] as num?)?.toInt() ?? 30;
                        final sFinal =
                            (s['final_price'] as num?)?.toDouble() ?? 0;
                        final sOriginal =
                            (s['original_price'] as num?)?.toDouble() ?? 0;
                        final sDiscount =
                            (s['discount_amount'] as num?)?.toDouble() ?? 0;
                        final variantLabel =
                            s['variant_label']?.toString() ?? '';

                        final sDisplayPrice = sDiscount > 0
                            ? sFinal
                            : sOriginal;
                        final sUserAmount = showApprox
                            ? sDisplayPrice * exchangeRate
                            : null;

                        return Container(
                          margin: const EdgeInsets.only(bottom: 6),
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: isDark
                                ? const Color(0xFF2A2A2A)
                                : Colors.grey[50],
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: isDark
                                  ? Colors.grey[700]!
                                  : Colors.grey[200]!,
                            ),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      sName,
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: isDark
                                            ? Colors.white
                                            : Colors.black87,
                                      ),
                                    ),
                                    Row(
                                      children: [
                                        if (variantLabel.isNotEmpty)
                                          Text(
                                            '$variantLabel • ',
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: isDark
                                                  ? Colors.white60
                                                  : Colors.grey[600],
                                            ),
                                          ),
                                        Text(
                                          '$sDuration min',
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: isDark
                                                ? Colors.white60
                                                : Colors.grey[600],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  if (sDiscount > 0)
                                    Text(
                                      formatPrice(sOriginal),
                                      style: TextStyle(
                                        fontSize: 10,
                                        decoration: TextDecoration.lineThrough,
                                        color: isDark
                                            ? Colors.white60
                                            : Colors.grey,
                                      ),
                                    ),
                                  Text(
                                    formatPrice(sDisplayPrice),
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: sDiscount > 0
                                          ? Colors.green
                                          : (isDark
                                                ? Colors.white70
                                                : Colors.black87),
                                    ),
                                  ),
                                  if (sUserAmount != null)
                                    Text(
                                      '≈ ${formatUserPrice(sUserAmount)}',
                                      style: TextStyle(
                                        fontSize: 9,
                                        fontStyle: FontStyle.italic,
                                        color: isDark
                                            ? Colors.white60
                                            : Colors.grey[600],
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        );
                      }),
                    ],

                    if (discountAmount > 0)
                      _buildDetailRow(
                        context,
                        icon: Icons.local_offer,
                        label: 'Discount',
                        value: '- ${formatPrice(discountAmount)}',
                        valueColor: Colors.green,
                      ),

                    if (extraCharge > 0)
                      _buildDetailRow(
                        context,
                        icon: Icons.add_circle,
                        label: 'Extra Charge',
                        value:
                            '+ ${formatPrice(extraCharge)}${extraNote != null && extraNote.isNotEmpty ? ' ($extraNote)' : ''}',
                        valueColor: Colors.orange,
                      ),

                    _buildDetailRow(
                      context,
                      icon: Icons.attach_money,
                      label: 'Total Price',
                      value: formatPrice(price),
                      valueColor: Colors.green,
                      subtitle: showApprox
                          ? '≈ ${formatUserPrice(price * exchangeRate)} '
                                'in $userCurrencyCode'
                          : null,
                    ),

                    if (cancelReason != null && cancelReason.isNotEmpty)
                      _buildDetailRow(
                        context,
                        icon: Icons.info_outline,
                        label: 'Cancellation Reason',
                        value: cancelReason,
                        valueColor: Colors.red,
                      ),
                  ],
                ),
              ),

              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () => Navigator.pop(context),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.primary,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: const Text('Close'),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildDetailRow(
    BuildContext context, {
    required IconData icon,
    required String label,
    required String value,
    Color? valueColor,
    String? subtitle,
  }) {
    final isDark = context.isDarkMode;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: AppTheme.primary.withValues(alpha: 0.1),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 18, color: AppTheme.primary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    color: isDark ? Colors.white60 : Colors.grey[500],
                  ),
                ),
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color:
                        valueColor ??
                        (isDark ? Colors.white : Colors.grey[800]),
                  ),
                ),
                if (subtitle != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 11,
                        fontStyle: FontStyle.italic,
                        color: isDark
                            ? Colors.blue.shade300
                            : Colors.blue.shade700,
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
