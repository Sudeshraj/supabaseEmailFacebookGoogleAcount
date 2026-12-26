// lib/screens/owner/analytics_screen.dart

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../extensions/context_extensions.dart';
import '../../theme/app_theme.dart';
import '../../services/currency_service.dart';
import '../../services/timezone_service.dart';

/// Error whose message is safe to show to the user.
class _AnalyticsError implements Exception {
  final String message;
  const _AnalyticsError(this.message);
  @override
  String toString() => message;
}

class AnalyticsScreen extends StatefulWidget {
  final String? salonId;
  final String role; // 'owner', 'barber'

  const AnalyticsScreen({super.key, this.salonId, required this.role});

  @override
  State<AnalyticsScreen> createState() => _AnalyticsScreenState();
}

class _AnalyticsScreenState extends State<AnalyticsScreen> {
  // Default business timezone (DB default - NOT user timezone!)
  static const String _kDefaultSalonTimezone = 'Asia/Colombo';

  // Rows fetched per request (Supabase returns max 1000 rows per request)
  static const int _kPageSize = 1000;

  final supabase = Supabase.instance.client;

  // ==================== CURRENCY SERVICE ====================
  final CurrencyService _currencyService = CurrencyService.instance;

  // Empty until loaded from DB - fallback getter is used meanwhile
  String _salonCurrencyCode = '';

  // ==================== TIMEZONE ====================
  String _salonTimezone = '';
  String _userTimezone = '';

  String get _effectiveCurrencyCode {
    if (_salonCurrencyCode.isNotEmpty) return _salonCurrencyCode;
    if (_salonTimezone.isNotEmpty) {
      return TimezoneService.getCurrencyForTimezone(_salonTimezone);
    }
    return 'LKR';
  }

  String get _salonCurrencySymbol =>
      _currencyService.getSymbol(_effectiveCurrencyCode);

  bool get _isDifferentTimezone {
    return _salonTimezone.isNotEmpty &&
        _userTimezone.isNotEmpty &&
        _salonTimezone != _userTimezone;
  }

  // ==================== STATE ====================
  bool _isLoading = true; // full-screen loader (first load / retry)
  bool _refreshing = false; // silent refresh (period change / pull / button)
  bool _hasData = false;
  String? _errorMessage;
  String? _salonName;

  // Stale-response guard
  int _loadSeq = 0;

  // Selected period + the period the displayed data belongs to
  String _selectedPeriod = 'This Month';
  String _loadedPeriod = 'This Month';

  // Analytics data
  Map<String, dynamic> _analyticsData = {};
  List<Map<String, dynamic>> _revenueTrend = [];
  List<Map<String, dynamic>> _appointmentTrend = [];
  List<Map<String, dynamic>> _serviceDistribution = [];
  List<Map<String, dynamic>> _barberPerformance = [];
  List<Map<String, dynamic>> _peakHours = [];
  bool _trendByMonth = false;

  // Responsive values (computed in build)
  bool _isWeb = false;
  bool _isTablet = false;
  bool _isDark = false;
  double _screenWidth = 0;
  bool get _isMobile => _screenWidth < 600;

  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadData();
    });
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  // ============================================================
  // SMALL HELPERS
  // ============================================================

  double _asDouble(dynamic v) {
    if (v is num) return v.toDouble();
    if (v is String) return double.tryParse(v) ?? 0.0;
    return 0.0;
  }

  int _asInt(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v) ?? 0;
    return 0;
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
    if (e is _AnalyticsError) return e.message;
    return 'Could not load analytics. Please check your connection and try again.';
  }

  // ============================================================
  // CURRENCY HELPERS
  // ============================================================

  String _formatPrice(dynamic price) {
    return _currencyService.format(
      price: price,
      currencyCode: _effectiveCurrencyCode,
    );
  }

  /// Compact price with 1 decimal for "k"/"M"
  String _formatCompactPrice(dynamic price) {
    final num value = price is num ? price : (num.tryParse('$price') ?? 0);

    if (value >= 1000000) {
      return '$_salonCurrencySymbol${(value / 1000000).toStringAsFixed(1)}M';
    } else if (value >= 1000) {
      return '$_salonCurrencySymbol${(value / 1000).toStringAsFixed(1)}k';
    } else {
      return '$_salonCurrencySymbol${value.toStringAsFixed(0)}';
    }
  }

  // ============================================================
  // TIMEZONE HELPERS
  // ============================================================

  String _getSalonTimezoneDisplay() {
    final tz = _salonTimezone.isNotEmpty
        ? _salonTimezone
        : _kDefaultSalonTimezone;
    return TimezoneService.getFullTimezoneDisplayFor(tz);
  }

  String _getUserTimezoneDisplay() {
    return TimezoneService.getFullTimezoneDisplayFor(_userTimezone);
  }

  /// "Now" in the business timezone (falls back to default business tz, NOT device)
  DateTime _salonNowFor(String timezone) {
    final tz = timezone.isNotEmpty ? timezone : _kDefaultSalonTimezone;
    try {
      return TimezoneService.getNowInTimezone(tz);
    } catch (e) {
      debugPrint('Error getting business now: $e');
      return DateTime.now();
    }
  }

  List<String> _extractServiceNamesList(Map<String, dynamic> appointment) {
    final result = <String>[];
    final apptServices = appointment['appointment_services'];
    if (apptServices is! List) return result;

    for (final aps in apptServices) {
      if (aps is! Map) continue;

      final snapshotName = aps['service_name']?.toString();
      if (snapshotName != null && snapshotName.isNotEmpty) {
        result.add(snapshotName);
        continue;
      }

      final svc = aps['services'];
      if (svc is Map) {
        final svcName = svc['name']?.toString();
        if (svcName != null && svcName.isNotEmpty) {
          result.add(svcName);
        }
      }
    }
    return result;
  }

  // ============================================================
  // DATE RANGE (uses BUSINESS timezone)
  // ============================================================
  Map<String, String> _getDateRange(DateTime now, String period) {
    final fmt = DateFormat('yyyy-MM-dd');
    DateTime start;

    switch (period) {
      case 'Today':
        start = DateTime(now.year, now.month, now.day);
        break;
      case 'This Week':
        start = DateTime(now.year, now.month, now.day - (now.weekday - 1));
        break;
      case 'This Year':
        start = DateTime(now.year, 1, 1);
        break;
      case 'This Month':
      default:
        start = DateTime(now.year, now.month, 1);
    }

    return {
      'start': fmt.format(start),
      'end': fmt.format(DateTime(now.year, now.month, now.day)),
    };
  }

  // ============================================================
  // PAGED FETCH (Supabase returns max 1000 rows per request)
  // ============================================================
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
  // LOAD DATA
  // ============================================================

  /// Returns true on success (or when superseded by a newer load).
  /// [showLoader] = full-screen spinner. Otherwise old data stays on screen.
  /// [keepOnError] = on failure keep old data and show a snackbar.
  Future<bool> _loadData({
    bool showLoader = true,
    bool keepOnError = false,
  }) async {
    if (!mounted) return true;
    final seq = ++_loadSeq;
    final period = _selectedPeriod;

    setState(() {
      if (showLoader) {
        _isLoading = true;
        _errorMessage = null;
      } else {
        _refreshing = true;
      }
    });

    try {
      final currentUser = supabase.auth.currentUser;
      if (currentUser == null) {
        throw const _AnalyticsError('Please login to view analytics');
      }

      final isOwner = widget.role == 'owner';

      int? salonIdInt;
      if (widget.salonId != null) {
        salonIdInt = int.tryParse(widget.salonId!);
        if (salonIdInt == null) {
          throw const _AnalyticsError('Invalid business ID');
        }
      }
      if (isOwner && salonIdInt == null) {
        throw const _AnalyticsError('No business selected');
      }

      // STEP 1: business info
      String? newName;
      String? newCurrency;
      String? newTimezone;

      if (salonIdInt != null) {
        final salonResponse = await supabase
            .from('salons')
            .select('name, currency_code, timezone')
            .eq('id', salonIdInt)
            .maybeSingle();

        if (seq != _loadSeq) return true;

        if (salonResponse != null) {
          final name = salonResponse['name']?.toString();
          if (name != null && name.isNotEmpty) newName = name;

          final currencyCode = salonResponse['currency_code']?.toString();
          if (currencyCode != null && currencyCode.isNotEmpty) {
            newCurrency = currencyCode;
          }

          final timezone = salonResponse['timezone']?.toString();
          if (timezone != null && timezone.isNotEmpty) newTimezone = timezone;
        }
      }

      // STEP 2: user timezone (not critical)
      var userTz = '';
      try {
        final prefs = await SharedPreferences.getInstance();
        userTz =
            prefs.getString(TimezoneService.kUserTimezone) ??
            TimezoneService.getCurrentTimezone();
      } catch (e) {
        debugPrint('Could not read user timezone: $e');
      }
      if (userTz.isEmpty) userTz = _kDefaultSalonTimezone;

      if (seq != _loadSeq) return true;

      // STEP 3: appointments for the selected period
      final effectiveTz = newTimezone ?? _salonTimezone;
      final range = _getDateRange(_salonNowFor(effectiveTz), period);
      final startDate = range['start']!;
      final endDate = range['end']!;
      final uid = currentUser.id;
      final sid = salonIdInt;

      final select = isOwner
          ? '''
              status,
              price,
              appointment_date,
              start_time,
              customer_id,
              barber_id,
              profiles!appointments_barber_id_fkey (
                full_name
              ),
              appointment_services (
                service_name,
                services (
                  name
                )
              )
            '''
          : '''
              status,
              price,
              appointment_date,
              start_time,
              customer_id,
              appointment_services (
                service_name,
                services (
                  name
                )
              )
            ''';

      final rows = await _fetchAll((from, to) {
        var q = supabase
            .from('appointments')
            .select(select)
            .gte('appointment_date', startDate)
            .lte('appointment_date', endDate);

        if (isOwner) {
          q = q.eq('salon_id', sid!);
        } else {
          q = q.eq('barber_id', uid);
          if (sid != null) q = q.eq('salon_id', sid);
        }

        return q
            .order('appointment_date', ascending: true)
            .order('id', ascending: true)
            .range(from, to);
      });

      if (seq != _loadSeq) return true;

      final result = _compute(
        rows,
        byMonth: period == 'This Year',
        includeBarbers: isOwner,
      );

      if (!mounted) return true;
      setState(() {
        if (newName != null) _salonName = newName;
        if (newCurrency != null) _salonCurrencyCode = newCurrency;
        if (newTimezone != null) _salonTimezone = newTimezone;
        _userTimezone = userTz;

        _analyticsData = result['summary'] as Map<String, dynamic>;
        _revenueTrend = result['trend'] as List<Map<String, dynamic>>;
        _appointmentTrend = _revenueTrend;
        _serviceDistribution = result['services'] as List<Map<String, dynamic>>;
        _barberPerformance = result['barbers'] as List<Map<String, dynamic>>;
        _peakHours = result['peak'] as List<Map<String, dynamic>>;
        _trendByMonth = period == 'This Year';

        _loadedPeriod = period;
        _hasData = true;
        _errorMessage = null;
        _isLoading = false;
        _refreshing = false;
      });
      return true;
    } catch (e) {
      debugPrint('Analytics load error: $e');
      if (!mounted) return true;
      if (seq != _loadSeq) return true;

      final message = _friendlyError(e);

      if (keepOnError && _hasData) {
        setState(() => _refreshing = false);
        _snack(message);
      } else {
        setState(() {
          _errorMessage = message;
          _hasData = false;
          _analyticsData = {};
          _revenueTrend = [];
          _appointmentTrend = [];
          _serviceDistribution = [];
          _barberPerformance = [];
          _peakHours = [];
          _isLoading = false;
          _refreshing = false;
        });
      }
      return false;
    }
  }

  // ============================================================
  // COMPUTE ANALYTICS (same rules for owner and employee)
  // - revenue / services / peak hours / retention / employee
  //   performance count COMPLETED appointments only
  // - appointment trend counts all statuses
  // ============================================================
  Map<String, dynamic> _compute(
    List<Map<String, dynamic>> rows, {
    required bool byMonth,
    required bool includeBarbers,
  }) {
    double totalRevenue = 0.0;
    int completedCount = 0;
    int pendingCount = 0;
    int cancelledCount = 0;
    int noShowCount = 0;

    final dayCount = <String, int>{};
    final dayRevenue = <String, double>{};
    final serviceCounts = <String, int>{};
    final hourCounts = <int, int>{};
    final customerCounts = <String, int>{};

    final barberCount = <String, int>{};
    final barberRevenue = <String, double>{};
    final barberName = <String, String>{};

    for (final row in rows) {
      final status = row['status']?.toString() ?? 'pending';
      final price = _asDouble(row['price']);
      final isCompleted = status == 'completed';

      switch (status) {
        case 'completed':
          totalRevenue += price;
          completedCount++;
          break;
        case 'pending':
        case 'confirmed':
          pendingCount++;
          break;
        case 'cancelled':
          cancelledCount++;
          break;
        case 'no_show':
          noShowCount++;
          break;
      }

      final date = row['appointment_date']?.toString();
      if (date != null && date.length >= 7) {
        final key = byMonth ? date.substring(0, 7) : date;
        dayCount[key] = (dayCount[key] ?? 0) + 1;
        if (isCompleted) {
          dayRevenue[key] = (dayRevenue[key] ?? 0.0) + price;
        }
      }

      if (!isCompleted) continue;

      for (final name in _extractServiceNamesList(row)) {
        serviceCounts[name] = (serviceCounts[name] ?? 0) + 1;
      }

      final time = row['start_time']?.toString();
      if (time != null && time.isNotEmpty) {
        final hour = int.tryParse(time.split(':').first);
        if (hour != null && hour >= 0 && hour <= 23) {
          hourCounts[hour] = (hourCounts[hour] ?? 0) + 1;
        }
      }

      final customerId = row['customer_id']?.toString();
      if (customerId != null && customerId.isNotEmpty) {
        customerCounts[customerId] = (customerCounts[customerId] ?? 0) + 1;
      }

      if (includeBarbers) {
        final barberId = row['barber_id']?.toString();
        if (barberId != null && barberId.isNotEmpty) {
          final profile = row['profiles'];
          if (profile is Map) {
            final n = profile['full_name']?.toString();
            if (n != null && n.isNotEmpty) barberName[barberId] = n;
          }
          barberCount[barberId] = (barberCount[barberId] ?? 0) + 1;
          barberRevenue[barberId] = (barberRevenue[barberId] ?? 0.0) + price;
        }
      }
    }

    final trendKeys = dayCount.keys.toList()..sort();
    final trend = trendKeys
        .map(
          (k) => <String, dynamic>{
            'date': k,
            'count': dayCount[k] ?? 0,
            'revenue': dayRevenue[k] ?? 0.0,
          },
        )
        .toList();

    final services =
        serviceCounts.entries
            .map((e) => <String, dynamic>{'service': e.key, 'count': e.value})
            .toList()
          ..sort((a, b) => (b['count'] as int).compareTo(a['count'] as int));

    final peak =
        hourCounts.entries
            .map((e) => <String, dynamic>{'hour': e.key, 'count': e.value})
            .toList()
          ..sort((a, b) => (a['hour'] as int).compareTo(b['hour'] as int));

    final barbers =
        barberCount.entries
            .map(
              (e) => <String, dynamic>{
                'barber_id': e.key,
                'barber_name': barberName[e.key] ?? 'Unknown',
                'count': e.value,
                'revenue': barberRevenue[e.key] ?? 0.0,
              },
            )
            .toList()
          ..sort((a, b) => (b['count'] as int).compareTo(a['count'] as int));

    final repeatCustomers = customerCounts.values
        .where((count) => count > 1)
        .length;
    final totalCustomers = customerCounts.length;
    final retentionRate = totalCustomers > 0
        ? (repeatCustomers / totalCustomers) * 100
        : 0.0;

    return {
      'summary': <String, dynamic>{
        'total_revenue': totalRevenue,
        'completed_count': completedCount,
        'pending_count': pendingCount,
        'cancelled_count': cancelledCount,
        'no_show_count': noShowCount,
        'total_customers': totalCustomers,
        'repeat_customers': repeatCustomers,
        'retention_rate': retentionRate,
        'avg_revenue_per_appointment': completedCount > 0
            ? totalRevenue / completedCount
            : 0.0,
      },
      'trend': trend,
      'services': services,
      'barbers': barbers,
      'peak': peak,
    };
  }

  // ============================================================
  // ACTIONS
  // ============================================================

  Future<void> _changePeriod(String period) async {
    if (period == _selectedPeriod) return;
    setState(() => _selectedPeriod = period);

    final ok = await _loadData(showLoader: false, keepOnError: true);
    if (!ok && mounted) {
      // Load failed: selector must match the data that is still on screen
      setState(() => _selectedPeriod = _loadedPeriod);
    }
  }

  Future<void> _reload() async {
    await _loadData(showLoader: !_hasData, keepOnError: true);
  }

  Future<void> _pullToRefresh() async {
    await _loadData(showLoader: false, keepOnError: true);
  }

  // ============================================================
  // BUILD
  // ============================================================
  @override
  Widget build(BuildContext context) {
    _isWeb = context.isWeb;
    _isTablet = context.isTablet;
    _isDark = context.isDarkMode;
    _screenWidth = MediaQuery.sizeOf(context).width;

    final busy = _isLoading || _refreshing;

    return Scaffold(
      backgroundColor: _isDark ? const Color(0xFF121212) : Colors.white,
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.role == 'barber' ? 'My Analytics' : 'Analytics',
              style: TextStyle(
                fontSize: _isWeb ? 20 : 18,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
            if (_salonName != null)
              Text(
                _salonName!,
                style: TextStyle(
                  fontSize: _isWeb ? 13 : 12,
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
        centerTitle: _isWeb,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.white),
          onPressed: () => Navigator.of(context).maybePop(),
          tooltip: 'Back',
        ),
        actions: [
          if (!_isLoading && _errorMessage == null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    _effectiveCurrencyCode,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ),
          IconButton(
            icon: const Icon(Icons.refresh, color: Colors.white),
            tooltip: 'Refresh',
            onPressed: busy ? null : _reload,
          ),
        ],
      ),
      body: SafeArea(child: _buildBody()),
    );
  }

  Widget _buildBody() {
    if (_isLoading) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const CircularProgressIndicator(color: AppTheme.primary),
            const SizedBox(height: 16),
            Text(
              'Loading analytics...',
              style: TextStyle(color: _isDark ? Colors.white60 : Colors.grey),
            ),
          ],
        ),
      );
    }

    if (_errorMessage != null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.error_outline,
                size: 64,
                color: _isDark ? Colors.white30 : Colors.grey[400],
              ),
              const SizedBox(height: 16),
              Text(
                _errorMessage!,
                style: TextStyle(
                  color: _isDark ? Colors.white60 : Colors.grey[600],
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 24),
              ElevatedButton(
                onPressed: () => _loadData(),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primary,
                  foregroundColor: Colors.white,
                ),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }

    return _isWeb ? _buildWebLayout() : _buildMobileLayout();
  }

  // WEB LAYOUT
  Widget _buildWebLayout() {
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 1200),
        child: Scrollbar(
          controller: _scrollController,
          thumbVisibility: true,
          trackVisibility: true,
          thickness: 8.0,
          radius: const Radius.circular(10),
          scrollbarOrientation: ScrollbarOrientation.right,
          child: RefreshIndicator(
            onRefresh: _pullToRefresh,
            child: SingleChildScrollView(
              controller: _scrollController,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(24),
              child: _buildContent(),
            ),
          ),
        ),
      ),
    );
  }

  // MOBILE LAYOUT
  Widget _buildMobileLayout() {
    return RefreshIndicator(
      onRefresh: _pullToRefresh,
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        child: _buildContent(),
      ),
    );
  }

  // CONTENT
  Widget _buildContent() {
    return Column(
      children: [
        if (_refreshing) ...[
          const ClipRRect(
            borderRadius: BorderRadius.all(Radius.circular(4)),
            child: LinearProgressIndicator(
              minHeight: 3,
              color: AppTheme.primary,
            ),
          ),
          const SizedBox(height: 8),
        ],
        if (_isDifferentTimezone) _buildTimezoneInfoBanner(),
        if (_isDifferentTimezone) const SizedBox(height: 12),
        _buildPeriodSelector(),
        const SizedBox(height: 16),
        _buildKPICards(),
        const SizedBox(height: 16),
        _buildRevenueTrend(),
        const SizedBox(height: 16),
        _buildAppointmentTrend(),
        const SizedBox(height: 16),
        _buildServiceDistribution(),
        const SizedBox(height: 16),
        _buildPeakHours(),
        const SizedBox(height: 16),
        _buildCustomerRetention(),
        const SizedBox(height: 16),
        if (widget.role == 'owner') _buildBarberPerformance(),
      ],
    );
  }

  // ============================================================
  // SHARED CARD WIDGETS
  // ============================================================
  Widget _card({required Widget child, double padding = 16}) {
    return Card(
      elevation: 2,
      color: _isDark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: _isDark
            ? BorderSide(color: Colors.grey[800]!, width: 0.5)
            : BorderSide.none,
      ),
      child: Padding(padding: EdgeInsets.all(padding), child: child),
    );
  }

  Widget _cardTitle(IconData icon, String title, {String? trailing}) {
    return Row(
      children: [
        Icon(icon, color: AppTheme.primary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            title,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: _isDark ? Colors.white : Colors.black87,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (trailing != null)
          Text(
            trailing,
            style: TextStyle(
              fontSize: 11,
              color: _isDark ? Colors.white70 : Colors.grey[500],
            ),
          ),
      ],
    );
  }

  /// Bar chart. Scrolls horizontally when there are too many bars to fit.
  Widget _buildBarChart({
    required List<Map<String, dynamic>> items,
    required double maxValue,
    required double Function(Map<String, dynamic>) valueOf,
    required String Function(Map<String, dynamic>) topLabel,
    required String Function(Map<String, dynamic>) bottomLabel,
    required List<Color> colors,
    double topFontSize = 9,
  }) {
    final labelColor = _isDark ? Colors.white70 : Colors.grey;

    return SizedBox(
      height: 150,
      child: LayoutBuilder(
        builder: (context, constraints) {
          const slotWidth = 36.0;
          final needed = items.length * slotWidth;
          final overflowing = needed > constraints.maxWidth;
          final width = overflowing ? needed : constraints.maxWidth;

          final chart = SizedBox(
            width: width,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: items.map((item) {
                final value = valueOf(item);
                final height = maxValue > 0 ? (value / maxValue) * 110 : 0.0;

                return Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Text(
                        topLabel(item),
                        style: TextStyle(
                          fontSize: topFontSize,
                          color: labelColor,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 2),
                      Container(
                        height: height > 0 ? height : 2,
                        width: 16,
                        decoration: BoxDecoration(
                          gradient: LinearGradient(colors: colors),
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        bottomLabel(item),
                        style: TextStyle(fontSize: 8, color: labelColor),
                        maxLines: 1,
                        overflow: TextOverflow.clip,
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
          );

          if (overflowing) {
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: chart,
            );
          }
          return chart;
        },
      ),
    );
  }

  // ============================================================
  // TIMEZONE INFO BANNER
  // ============================================================
  Widget _buildTimezoneInfoBanner() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.blue.withValues(alpha: _isDark ? 0.12 : 0.06),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: Colors.blue.withValues(alpha: _isDark ? 0.3 : 0.2),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.info_outline,
            size: 18,
            color: _isDark ? Colors.blue[300] : Colors.blue[700],
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Business timezone: ${_getSalonTimezoneDisplay()}',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: _isDark ? Colors.blue[300] : Colors.blue[700],
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'All analytics are shown in the business timezone. Your timezone: ${_getUserTimezoneDisplay()}',
                  style: TextStyle(
                    fontSize: 11,
                    color: _isDark ? Colors.white70 : Colors.grey[700],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ============================================================
  // PERIOD SELECTOR
  // ============================================================
  Widget _buildPeriodSelector() {
    const periods = ['Today', 'This Week', 'This Month', 'This Year'];

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: _isDark ? const Color(0xFF1E1E1E) : Colors.grey[100],
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: _isDark ? Colors.grey[800]! : Colors.grey[200]!,
        ),
      ),
      child: Row(
        children: periods.map((period) {
          final isSelected = _selectedPeriod == period;
          return Expanded(
            child: GestureDetector(
              onTap: () => _changePeriod(period),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 10),
                decoration: BoxDecoration(
                  color: isSelected
                      ? (_isDark ? const Color(0xFF2A2A2A) : Colors.white)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                  boxShadow: isSelected
                      ? [
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: _isDark ? 0.3 : 0.15,
                            ),
                            blurRadius: 8,
                            offset: const Offset(0, 2),
                          ),
                        ]
                      : null,
                ),
                child: Center(
                  child: Text(
                    period,
                    style: TextStyle(
                      fontWeight: isSelected
                          ? FontWeight.bold
                          : FontWeight.normal,
                      fontSize: _isMobile ? 11 : 13,
                      color: isSelected
                          ? AppTheme.primary
                          : (_isDark ? Colors.white60 : Colors.grey[600]),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  // ============================================================
  // KPI CARDS
  // ============================================================
  Widget _buildKPICards() {
    final data = _analyticsData;
    final revenue = _asDouble(data['total_revenue']);
    final completed = _asInt(data['completed_count']);
    final pending = _asInt(data['pending_count']);
    final cancelled = _asInt(data['cancelled_count']);
    final noShow = _asInt(data['no_show_count']);
    final avgRevenue = _asDouble(data['avg_revenue_per_appointment']);

    final children = <Widget>[
      _buildKPICard(
        title: 'Revenue',
        value: _formatPrice(revenue),
        icon: Icons.attach_money,
        iconText: _salonCurrencySymbol,
        color: Colors.green,
      ),
      _buildKPICard(
        title: 'Completed',
        value: '$completed',
        icon: Icons.check_circle,
        color: Colors.green,
      ),
      _buildKPICard(
        title: 'Pending',
        value: '$pending',
        icon: Icons.pending_actions,
        color: Colors.orange,
      ),
      _buildKPICard(
        title: 'Cancelled',
        value: '$cancelled',
        icon: Icons.cancel,
        color: Colors.red,
      ),
    ];

    if (noShow > 0) {
      children.add(
        _buildKPICard(
          title: 'No Show',
          value: '$noShow',
          icon: Icons.person_off,
          color: Colors.grey,
        ),
      );
    }

    children.add(
      _buildKPICard(
        title: 'Avg Revenue',
        value: _formatPrice(avgRevenue),
        icon: Icons.trending_up,
        iconText: _salonCurrencySymbol,
        color: Colors.purple,
      ),
    );

    return GridView.count(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      crossAxisCount: _isTablet ? 4 : 2,
      crossAxisSpacing: 12,
      mainAxisSpacing: 12,
      childAspectRatio: _isTablet ? 1.6 : 1.4,
      children: children,
    );
  }

  Widget _buildKPICard({
    required String title,
    required String value,
    IconData? icon,
    String? iconText,
    required Color color,
  }) {
    final shouldHideIconText = _isMobile && iconText != null;

    return _card(
      padding: 12,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (!shouldHideIconText)
            Container(
              padding: EdgeInsets.all(_isTablet ? 10 : 8),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(_isTablet ? 14.0 : 12.0),
              ),
              child: iconText != null
                  ? Center(
                      widthFactor: 1.0,
                      child: Text(
                        iconText,
                        style: TextStyle(
                          fontSize: (_isTablet ? 22 : 18) * 0.75,
                          fontWeight: FontWeight.bold,
                          color: color,
                        ),
                      ),
                    )
                  : Icon(
                      icon ?? Icons.bar_chart,
                      color: color,
                      size: _isTablet ? 32 : 28,
                    ),
            )
          else
            Icon(
              icon ?? Icons.attach_money,
              color: color,
              size: _isTablet ? 32 : 28,
            ),
          const SizedBox(height: 6),
          Text(
            value,
            style: TextStyle(
              fontSize: _isTablet ? 16 : 14,
              fontWeight: FontWeight.bold,
              color: color,
            ),
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 2),
          Text(
            title,
            style: TextStyle(
              fontSize: _isTablet ? 11 : 10,
              color: _isDark ? Colors.white60 : Colors.grey[600],
            ),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  // ============================================================
  // REVENUE TREND
  // ============================================================
  Widget _buildRevenueTrend() {
    if (_revenueTrend.isEmpty) {
      return _buildEmptyChart('No revenue data available');
    }

    double maxRevenue = _revenueTrend.fold<double>(0.0, (max, item) {
      final val = _asDouble(item['revenue']);
      return val > max ? val : max;
    });
    if (maxRevenue == 0) maxRevenue = 1.0;
    final chartMax = maxRevenue * 1.1;

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardTitle(
            Icons.trending_up,
            'Revenue Trend',
            trailing: _trendCountLabel(),
          ),
          const SizedBox(height: 12),
          _buildBarChart(
            items: _revenueTrend,
            maxValue: chartMax,
            valueOf: (item) => _asDouble(item['revenue']),
            topLabel: (item) => _formatCompactPrice(_asDouble(item['revenue'])),
            bottomLabel: (item) =>
                _formatDateLabel(item['date']?.toString() ?? ''),
            colors: const [AppTheme.primary, AppTheme.primaryLight],
            topFontSize: 8,
          ),
        ],
      ),
    );
  }

  String _trendCountLabel() {
    final n = _revenueTrend.length;
    if (_trendByMonth) return '$n ${n == 1 ? 'month' : 'months'}';
    return '$n ${n == 1 ? 'day' : 'days'}';
  }

  // ============================================================
  // APPOINTMENT TREND
  // ============================================================
  Widget _buildAppointmentTrend() {
    if (_appointmentTrend.isEmpty) {
      return _buildEmptyChart('No appointment data available');
    }

    final maxCount =
        _appointmentTrend.fold<int>(0, (max, item) {
          final val = _asInt(item['count']);
          return val > max ? val : max;
        }) +
        1;

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardTitle(
            Icons.calendar_today,
            'Appointment Trend',
            trailing: _trendCountLabel(),
          ),
          const SizedBox(height: 12),
          _buildBarChart(
            items: _appointmentTrend,
            maxValue: maxCount.toDouble(),
            valueOf: (item) => _asInt(item['count']).toDouble(),
            topLabel: (item) => '${_asInt(item['count'])}',
            bottomLabel: (item) =>
                _formatDateLabel(item['date']?.toString() ?? ''),
            colors: const [Colors.blue, Colors.lightBlue],
          ),
        ],
      ),
    );
  }

  // ============================================================
  // SERVICE DISTRIBUTION
  // ============================================================
  Widget _buildServiceDistribution() {
    if (_serviceDistribution.isEmpty) {
      return const SizedBox.shrink();
    }

    final total = _serviceDistribution.fold<int>(
      0,
      (sum, item) => sum + _asInt(item['count']),
    );

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardTitle(
            Icons.pie_chart,
            'Service Distribution',
            trailing:
                '${_serviceDistribution.length} ${_serviceDistribution.length == 1 ? 'service' : 'services'}',
          ),
          const SizedBox(height: 12),
          ..._serviceDistribution.take(5).map((item) {
            final service = item['service']?.toString() ?? 'Unknown';
            final count = _asInt(item['count']);
            final percentage = total > 0
                ? (count / total * 100).toStringAsFixed(1)
                : '0';

            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  SizedBox(
                    width: 80,
                    child: Text(
                      service,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: _isDark ? Colors.white : Colors.black87,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Expanded(
                    child: Container(
                      height: 8,
                      decoration: BoxDecoration(
                        color: _isDark ? Colors.grey[800] : Colors.grey[200],
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: FractionallySizedBox(
                        alignment: Alignment.centerLeft,
                        widthFactor: total > 0
                            ? (count / total).clamp(0.0, 1.0)
                            : 0,
                        child: Container(
                          decoration: BoxDecoration(
                            gradient: const LinearGradient(
                              colors: [AppTheme.primary, AppTheme.primaryLight],
                            ),
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '$count ($percentage%)',
                    style: TextStyle(
                      fontSize: 11,
                      color: _isDark ? Colors.white60 : Colors.grey[600],
                    ),
                  ),
                ],
              ),
            );
          }),
          if (_serviceDistribution.length > 5)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Center(
                child: Text(
                  '+ ${_serviceDistribution.length - 5} more services',
                  style: TextStyle(
                    fontSize: 11,
                    color: _isDark ? Colors.white70 : Colors.grey[500],
                    fontStyle: FontStyle.italic,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ============================================================
  // PEAK HOURS
  // ============================================================
  Widget _buildPeakHours() {
    if (_peakHours.isEmpty) {
      return const SizedBox.shrink();
    }

    final maxCount =
        _peakHours.fold<int>(0, (max, item) {
          final val = _asInt(item['count']);
          return val > max ? val : max;
        }) +
        1;

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardTitle(
            Icons.access_time,
            'Peak Hours',
            trailing:
                '${_peakHours.length} ${_peakHours.length == 1 ? 'hour' : 'hours'}',
          ),
          const SizedBox(height: 12),
          _buildBarChart(
            items: _peakHours,
            maxValue: maxCount.toDouble(),
            valueOf: (item) => _asInt(item['count']).toDouble(),
            topLabel: (item) => '${_asInt(item['count'])}',
            bottomLabel: (item) => _formatHour(_asInt(item['hour'])),
            colors: const [Colors.deepOrange, Colors.orange],
          ),
        ],
      ),
    );
  }

  // ============================================================
  // CUSTOMER RETENTION
  // ============================================================
  Widget _buildCustomerRetention() {
    final totalCustomers = _asInt(_analyticsData['total_customers']);
    final repeatCustomers = _asInt(_analyticsData['repeat_customers']);
    final retentionRate = _asDouble(_analyticsData['retention_rate']);

    if (totalCustomers == 0) {
      return const SizedBox.shrink();
    }

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardTitle(Icons.people, 'Customer Retention'),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: _buildRetentionStat(
                  label: 'Total Customers',
                  value: '$totalCustomers',
                  color: Colors.blue,
                ),
              ),
              Expanded(
                child: _buildRetentionStat(
                  label: 'Repeat Customers',
                  value: '$repeatCustomers',
                  color: Colors.green,
                ),
              ),
              Expanded(
                child: _buildRetentionStat(
                  label: 'Retention Rate',
                  value: '${retentionRate.toStringAsFixed(1)}%',
                  color: Colors.purple,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            height: 8,
            decoration: BoxDecoration(
              color: _isDark ? Colors.grey[800] : Colors.grey[200],
              borderRadius: BorderRadius.circular(4),
            ),
            child: FractionallySizedBox(
              alignment: Alignment.centerLeft,
              widthFactor: (retentionRate / 100).clamp(0.0, 1.0),
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      Colors.green,
                      retentionRate > 70 ? Colors.green : Colors.orange,
                    ],
                  ),
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            retentionRate > 70
                ? 'Excellent retention rate! 🎉'
                : retentionRate > 50
                ? 'Good retention rate 👍'
                : 'Work on improving retention 💪',
            style: TextStyle(
              fontSize: 12,
              color: retentionRate > 70
                  ? Colors.green
                  : retentionRate > 50
                  ? Colors.orange
                  : (_isDark ? Colors.white70 : Colors.grey),
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRetentionStat({
    required String label,
    required String value,
    required Color color,
  }) {
    return Column(
      children: [
        Text(
          value,
          style: TextStyle(
            fontSize: _isTablet ? 20 : 18,
            fontWeight: FontWeight.bold,
            color: color,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          label,
          style: TextStyle(
            fontSize: _isTablet ? 11 : 10,
            color: _isDark ? Colors.white60 : Colors.grey[600],
          ),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  // ============================================================
  // EMPLOYEE PERFORMANCE (Owner only)
  // ============================================================
  Widget _buildBarberPerformance() {
    if (_barberPerformance.isEmpty) {
      return const SizedBox.shrink();
    }

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardTitle(
            Icons.people,
            'Employee Performance',
            trailing:
                '${_barberPerformance.length} ${_barberPerformance.length == 1 ? 'employee' : 'employees'}',
          ),
          const SizedBox(height: 12),
          ..._barberPerformance.map((item) {
            final name = item['barber_name']?.toString() ?? 'Unknown';
            final count = _asInt(item['count']);
            final revenue = _asDouble(item['revenue']);

            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Container(
                    width: 4,
                    height: 30,
                    decoration: BoxDecoration(
                      color: AppTheme.primary,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: _isDark ? Colors.white : Colors.black87,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Row(
                          children: [
                            Text(
                              '$count ${count == 1 ? 'appointment' : 'appointments'}',
                              style: TextStyle(
                                fontSize: 11,
                                color: _isDark
                                    ? Colors.white60
                                    : Colors.grey[500],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                _formatPrice(revenue),
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: Colors.green,
                                  fontWeight: FontWeight.w500,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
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
                      color: AppTheme.primary.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.star,
                          size: 12,
                          color: AppTheme.primary,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '$count',
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            color: AppTheme.primary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }

  // ============================================================
  // HELPERS
  // ============================================================
  Widget _buildEmptyChart(String message) {
    return _card(
      padding: 20,
      child: SizedBox(
        width: double.infinity,
        child: Column(
          children: [
            Icon(
              Icons.insert_chart_outlined,
              size: 48,
              color: _isDark ? Colors.white30 : Colors.grey[300],
            ),
            const SizedBox(height: 8),
            Text(
              message,
              style: TextStyle(
                color: _isDark ? Colors.white60 : Colors.grey[500],
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  /// 'yyyy-MM-dd' -> 'dd/MM', 'yyyy-MM' -> 'Jan'
  String _formatDateLabel(String date) {
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final parts = date.split('-');
    if (parts.length == 3) {
      return '${parts[2]}/${parts[1]}';
    }
    if (parts.length == 2) {
      final m = int.tryParse(parts[1]);
      if (m != null && m >= 1 && m <= 12) return months[m - 1];
    }
    return date;
  }

  String _formatHour(int hour) {
    if (hour == 0) return '12 AM';
    if (hour < 12) return '$hour AM';
    if (hour == 12) return '12 PM';
    return '${hour - 12} PM';
  }
}
