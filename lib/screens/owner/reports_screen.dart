// lib/screens/owner/reports_screen.dart

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_application_1/extensions/context_extensions.dart';
import 'package:flutter_application_1/theme/app_theme.dart';
import 'package:flutter_application_1/services/currency_service.dart';
import 'package:flutter_application_1/services/timezone_service.dart';

/// Error whose message is safe to show to the user.
class _ReportsError implements Exception {
  final String message;
  const _ReportsError(this.message);
  @override
  String toString() => message;
}

class ReportsScreen extends StatefulWidget {
  final String? salonId;
  final String role;

  const ReportsScreen({super.key, this.salonId, required this.role});

  @override
  State<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends State<ReportsScreen> {
  // Default business timezone (DB default - NOT user timezone)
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
  bool _isLoading = true; // full-screen loader
  bool _refreshing = false; // silent refresh
  bool _hasData = false;
  bool _infoLoaded = false; // business info + user timezone loaded once
  String? _errorMessage;
  String? _salonName;

  // Stale-response guard
  int _loadSeq = 0;

  // Selected filters
  DateTime? _startDate;
  DateTime? _endDate;
  String _dateRange = 'This Month';
  String _selectedFilter = 'All';

  // Filters of the data that is on screen (used to undo a failed change)
  DateTime? _loadedStart;
  DateTime? _loadedEnd;
  String _loadedRange = 'This Month';
  String _loadedFilter = 'All';

  // Report data
  List<Map<String, dynamic>> _reportData = [];
  Map<String, dynamic> _summaryData = {};
  List<Map<String, dynamic>> _chartData = [];
  List<Map<String, dynamic>> _serviceStats = [];
  List<Map<String, dynamic>> _barberStats = [];

  // Responsive (computed in build)
  bool _isWeb = false;
  bool _isDark = false;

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
    if (e is _ReportsError) return e.message;
    return 'Could not load reports. Please check your connection and try again.';
  }

  String _formatPrice(dynamic price) {
    return _currencyService.format(
      price: price,
      currencyCode: _effectiveCurrencyCode,
    );
  }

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

  /// Start/end for a preset ('Custom' uses the stored dates).
  (DateTime, DateTime) _rangeFor(String preset, DateTime now) {
    final today = DateTime(now.year, now.month, now.day);
    switch (preset) {
      case 'Today':
        return (today, today);
      case 'This Week':
        return (
          DateTime(now.year, now.month, now.day - (now.weekday - 1)),
          today,
        );
      case 'Custom':
        final s = _startDate ?? DateTime(now.year, now.month, now.day - 30);
        final e = _endDate ?? today;
        return (s, e);
      case 'This Month':
      default:
        return (DateTime(now.year, now.month, 1), today);
    }
  }

  /// "No Show" -> "no_show", "Completed" -> "completed", "All" -> null
  String? _filterLabelToDbStatus(String label) {
    if (label == 'All') return null;
    return label.toLowerCase().replaceAll(' ', '_');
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
        if (svcName != null && svcName.isNotEmpty) result.add(svcName);
      }
    }
    return result;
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

    final rangeLabel = _dateRange;
    final statusFilter = _selectedFilter;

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
        throw const _ReportsError('Please login to view reports');
      }

      final role = widget.role;
      if (role != 'owner' && role != 'barber') {
        throw const _ReportsError('Reports are not available for this account');
      }

      int? salonIdInt;
      if (widget.salonId != null && widget.salonId!.isNotEmpty) {
        salonIdInt = int.tryParse(widget.salonId!);
        if (salonIdInt == null) {
          throw const _ReportsError('Invalid business ID');
        }
      }
      if (role == 'owner' && salonIdInt == null) {
        throw const _ReportsError('No business selected');
      }

      // STEP 1: business info + user timezone (once, or on retry)
      String? newName;
      String? newCurrency;
      String? newTimezone;
      String? userTz;

      if (showLoader || !_infoLoaded) {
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
            if (timezone != null && timezone.isNotEmpty) {
              newTimezone = timezone;
            }
          }
        }

        try {
          final prefs = await SharedPreferences.getInstance();
          userTz =
              prefs.getString(TimezoneService.kUserTimezone) ??
              TimezoneService.getCurrentTimezone();
        } catch (e) {
          debugPrint('Could not read user timezone: $e');
        }
        if (userTz == null || userTz.isEmpty) userTz = _kDefaultSalonTimezone;
      }

      if (seq != _loadSeq) return true;

      // STEP 2: date range (business timezone)
      final effectiveTz = newTimezone ?? _salonTimezone;
      final (start, end) = _rangeFor(rangeLabel, _salonNowFor(effectiveTz));
      final startStr = DateFormat('yyyy-MM-dd').format(start);
      final endStr = DateFormat('yyyy-MM-dd').format(end);

      // STEP 3: appointments
      final dbStatus = _filterLabelToDbStatus(statusFilter);
      final isOwner = role == 'owner';
      final uid = currentUser.id;
      final sid = salonIdInt;

      final rows = await _fetchAll((from, to) {
        var query = supabase
            .from('appointments')
            .select('''
              id,
              booking_number,
              customer_id,
              barber_id,
              appointment_date,
              start_time,
              end_time,
              status,
              price,
              salon_id,
              created_at,
              profiles!appointments_customer_id_fkey (
                full_name,
                email,
                phone
              ),
              appointment_services (
                service_name,
                services (
                  name
                )
              )
            ''')
            .gte('appointment_date', startStr)
            .lte('appointment_date', endStr);

        if (isOwner) {
          query = query.eq('salon_id', sid!);
        } else {
          query = query.eq('barber_id', uid);
          if (sid != null) query = query.eq('salon_id', sid);
        }

        if (dbStatus != null) {
          query = query.eq('status', dbStatus);
        }

        return query
            .order('appointment_date', ascending: false)
            .order('id', ascending: false)
            .range(from, to);
      });

      if (seq != _loadSeq) return true;

      final result = _compute(rows, includeBarbers: isOwner);

      // STEP 4: employee names (owner only, not critical)
      final barberCounts = result['barberCounts'] as Map<String, int>;
      final barberNames = <String, String>{};
      if (isOwner && barberCounts.isNotEmpty) {
        try {
          final barberResponse = await supabase
              .from('profiles')
              .select('id, full_name')
              .inFilter('id', barberCounts.keys.toList());
          for (final b in barberResponse) {
            final id = b['id']?.toString();
            if (id == null) continue;
            barberNames[id] = b['full_name']?.toString() ?? 'Unknown Employee';
          }
        } catch (e) {
          debugPrint('Could not load employee names: $e');
        }
      }

      if (seq != _loadSeq) return true;

      final barberStats =
          barberCounts.entries
              .map(
                (e) => <String, dynamic>{
                  'barber_id': e.key,
                  'barber_name': barberNames[e.key] ?? 'Unknown',
                  'count': e.value,
                },
              )
              .toList()
            ..sort((a, b) => (b['count'] as int).compareTo(a['count'] as int));

      if (!mounted) return true;
      setState(() {
        if (newName != null) _salonName = newName;
        if (newCurrency != null) _salonCurrencyCode = newCurrency;
        if (newTimezone != null) _salonTimezone = newTimezone;
        if (userTz != null) {
          _userTimezone = userTz;
          _infoLoaded = true;
        }

        _startDate = start;
        _endDate = end;
        _loadedStart = start;
        _loadedEnd = end;
        _loadedRange = rangeLabel;
        _loadedFilter = statusFilter;

        _reportData = result['rows'] as List<Map<String, dynamic>>;
        _chartData = result['chart'] as List<Map<String, dynamic>>;
        _serviceStats = result['services'] as List<Map<String, dynamic>>;
        _barberStats = barberStats;
        _summaryData = result['summary'] as Map<String, dynamic>;

        _hasData = true;
        _errorMessage = null;
        _isLoading = false;
        _refreshing = false;
      });
      return true;
    } catch (e) {
      debugPrint('Reports load error: $e');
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
          _reportData = [];
          _chartData = [];
          _serviceStats = [];
          _barberStats = [];
          _summaryData = {};
          _isLoading = false;
          _refreshing = false;
        });
      }
      return false;
    }
  }

  // ============================================================
  // COMPUTE (revenue counts COMPLETED appointments only)
  // ============================================================
  Map<String, dynamic> _compute(
    List<Map<String, dynamic>> rows, {
    required bool includeBarbers,
  }) {
    final List<Map<String, dynamic>> processed = [];
    double totalRevenue = 0.0;
    int completedCount = 0;
    int pendingCount = 0;
    int cancelledCount = 0;
    int noShowCount = 0;

    final dailyData = <String, int>{};
    final serviceData = <String, int>{};
    final barberCounts = <String, int>{};

    for (final item in rows) {
      final customer = item['profiles'];
      final price = _asDouble(item['price']);
      final status = item['status']?.toString() ?? 'pending';
      final date = item['appointment_date']?.toString() ?? '';

      switch (status) {
        case 'completed':
          completedCount++;
          totalRevenue += price;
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

      if (date.isNotEmpty) {
        dailyData[date] = (dailyData[date] ?? 0) + 1;
      }

      final serviceNames = _extractServiceNamesList(item);
      for (final name in serviceNames) {
        serviceData[name] = (serviceData[name] ?? 0) + 1;
      }

      if (includeBarbers) {
        final barberId = item['barber_id']?.toString();
        if (barberId != null && barberId.isNotEmpty) {
          barberCounts[barberId] = (barberCounts[barberId] ?? 0) + 1;
        }
      }

      processed.add({
        'id': item['id'],
        'booking_number': item['booking_number'],
        'customer_name':
            (customer is Map ? customer['full_name']?.toString() : null) ??
            'Unknown',
        'service_name': serviceNames.isEmpty
            ? 'Unknown'
            : serviceNames.join(', '),
        'appointment_date': date,
        'start_time': item['start_time'],
        'end_time': item['end_time'],
        'status': status,
        'price': price,
      });
    }

    final chartKeys = dailyData.keys.toList()..sort();
    final chart = chartKeys
        .map((k) => <String, dynamic>{'date': k, 'count': dailyData[k] ?? 0})
        .toList();

    final services =
        serviceData.entries
            .map((e) => <String, dynamic>{'service': e.key, 'count': e.value})
            .toList()
          ..sort((a, b) => (b['count'] as int).compareTo(a['count'] as int));

    return {
      'rows': processed,
      'chart': chart,
      'services': services,
      'barberCounts': barberCounts,
      'summary': <String, dynamic>{
        'total_appointments': rows.length,
        'total_revenue': totalRevenue,
        'completed': completedCount,
        'pending': pendingCount,
        'cancelled': cancelledCount,
        'no_show': noShowCount,
      },
    };
  }

  // ============================================================
  // FILTER ACTIONS
  // ============================================================
  void _revertFilters() {
    _dateRange = _loadedRange;
    _selectedFilter = _loadedFilter;
    _startDate = _loadedStart;
    _endDate = _loadedEnd;
  }

  Future<void> _applyAndLoad() async {
    final ok = await _loadData(showLoader: false, keepOnError: true);
    if (!ok && mounted) {
      // load failed: filters must match the data that is still on screen
      setState(_revertFilters);
    }
  }

  Future<void> _changePreset(String range) async {
    if (range == 'Custom') {
      await _selectDateRange();
      return;
    }
    if (range == _dateRange) return;
    setState(() => _dateRange = range);
    await _applyAndLoad();
  }

  Future<void> _changeStatus(String status) async {
    if (status == _selectedFilter) return;
    setState(() => _selectedFilter = status);
    await _applyAndLoad();
  }

  DateTime _clampDate(DateTime d, DateTime first, DateTime last) {
    if (d.isBefore(first)) return first;
    if (d.isAfter(last)) return last;
    return d;
  }

  Future<void> _selectDateRange() async {
    final now = _salonNowFor(_salonTimezone);
    final today = DateTime(now.year, now.month, now.day);
    final first = DateTime(2020, 1, 1);

    final initStart = _clampDate(
      _startDate ?? DateTime(today.year, today.month, today.day - 30),
      first,
      today,
    );
    var initEnd = _clampDate(_endDate ?? today, first, today);
    if (initEnd.isBefore(initStart)) initEnd = initStart;

    final picked = await showDateRangePicker(
      context: context,
      firstDate: first,
      lastDate: today,
      initialDateRange: DateTimeRange(start: initStart, end: initEnd),
    );

    if (picked == null || !mounted) return; // cancelled: nothing changes

    setState(() {
      _startDate = DateTime(
        picked.start.year,
        picked.start.month,
        picked.start.day,
      );
      _endDate = DateTime(picked.end.year, picked.end.month, picked.end.day);
      _dateRange = 'Custom';
    });
    await _applyAndLoad();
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
    _isDark = context.isDarkMode;

    return Scaffold(
      backgroundColor: _isDark ? const Color(0xFF121212) : Colors.white,
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.role == 'barber' ? 'My Reports' : 'Reports',
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
            if (_salonName != null)
              Text(
                _salonName!,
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
        centerTitle: _isWeb,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.white),
          onPressed: () => Navigator.of(context).maybePop(),
          tooltip: 'Back',
        ),
        actions: [
          if (!_isLoading && _errorMessage == null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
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
        ],
      ),
      body: _buildBody(),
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
              'Loading reports...',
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

    return SafeArea(child: _isWeb ? _buildWebLayout() : _buildMobileLayout());
  }

  // WEB LAYOUT
  Widget _buildWebLayout() {
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 1200),
        child: Column(
          children: [
            _buildFilters(),
            Expanded(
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
                    padding: const EdgeInsets.all(16),
                    child: _buildContent(),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // MOBILE LAYOUT
  Widget _buildMobileLayout() {
    return Column(
      children: [
        _buildFilters(),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _pullToRefresh,
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(16),
              child: _buildContent(),
            ),
          ),
        ),
      ],
    );
  }

  // CONTENT
  Widget _buildContent() {
    return Column(
      children: [
        if (_isDifferentTimezone) _buildTimezoneInfoBanner(),
        if (_isDifferentTimezone) const SizedBox(height: 12),
        _buildSummaryCards(),
        const SizedBox(height: 16),
        _buildChart(),
        const SizedBox(height: 16),
        _buildServiceStats(),
        const SizedBox(height: 16),
        if (widget.role == 'owner') _buildBarberStats(),
        const SizedBox(height: 16),
        _buildReportTable(),
        const SizedBox(height: 20),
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
        side: BorderSide(
          color: _isDark ? Colors.grey[800]! : Colors.grey[200]!,
          width: 1,
        ),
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
                  'All reports are shown in the business timezone. Your timezone: ${_getUserTimezoneDisplay()}',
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
  // FILTERS
  // ============================================================
  Widget _filterChip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: FilterChip(
        label: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            color: selected
                ? Colors.white
                : (_isDark ? Colors.white70 : Colors.grey[700]),
          ),
        ),
        selected: selected,
        onSelected: (_) => onTap(),
        backgroundColor: _isDark ? const Color(0xFF2A2A2A) : Colors.grey[100],
        selectedColor: AppTheme.primary,
        checkmarkColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 8),
      ),
    );
  }

  Widget _buildFilters() {
    const dateRanges = ['Today', 'This Week', 'This Month', 'Custom'];
    const statuses = ['All', 'Completed', 'Pending', 'Cancelled', 'No Show'];

    return Container(
      padding: const EdgeInsets.all(12),
      color: _isDark ? const Color(0xFF1E1E1E) : Colors.white,
      child: Column(
        children: [
          Row(
            children: [
              Text(
                'Date:',
                style: TextStyle(
                  fontWeight: FontWeight.w500,
                  color: _isDark ? Colors.white : Colors.black87,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: dateRanges
                        .map(
                          (range) => _filterChip(
                            label: range,
                            selected: _dateRange == range,
                            onTap: () => _changePreset(range),
                          ),
                        )
                        .toList(),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Text(
                'Status:',
                style: TextStyle(
                  fontWeight: FontWeight.w500,
                  color: _isDark ? Colors.white : Colors.black87,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: statuses
                        .map(
                          (status) => _filterChip(
                            label: status,
                            selected: _selectedFilter == status,
                            // tapping the selected chip again = back to "All"
                            onTap: () => _changeStatus(
                              _selectedFilter == status ? 'All' : status,
                            ),
                          ),
                        )
                        .toList(),
                  ),
                ),
              ),
            ],
          ),
          if (_dateRange == 'Custom' && _startDate != null && _endDate != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '${DateFormat('MMM dd, yyyy').format(_startDate!)} - ${DateFormat('MMM dd, yyyy').format(_endDate!)}',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppTheme.primary,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          if (_refreshing)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: ClipRRect(
                borderRadius: BorderRadius.all(Radius.circular(4)),
                child: LinearProgressIndicator(
                  minHeight: 3,
                  color: AppTheme.primary,
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ============================================================
  // SUMMARY CARDS
  // ============================================================
  Widget _buildSummaryCards() {
    final total = _asInt(_summaryData['total_appointments']);
    final revenue = _asDouble(_summaryData['total_revenue']);
    final completed = _asInt(_summaryData['completed']);
    final pending = _asInt(_summaryData['pending']);
    final cancelled = _asInt(_summaryData['cancelled']);
    final noShow = _asInt(_summaryData['no_show']);

    final isMobile = MediaQuery.sizeOf(context).width < 600;

    final cards = <Widget>[
      _buildSummaryCard(
        title: 'Total Appointments',
        value: '$total',
        icon: Icons.calendar_today,
        color: Colors.blue,
      ),
      _buildSummaryCard(
        title: 'Revenue',
        value: _formatPrice(revenue),
        icon: Icons.attach_money,
        iconText: _salonCurrencySymbol,
        color: Colors.green,
        hideIconTextOnMobile: isMobile,
      ),
      _buildSummaryCard(
        title: 'Completed',
        value: '$completed',
        icon: Icons.check_circle,
        color: Colors.green,
      ),
      _buildSummaryCard(
        title: 'Pending',
        value: '$pending',
        icon: Icons.pending_actions,
        color: Colors.orange,
      ),
    ];

    if (cancelled > 0) {
      cards.add(
        _buildSummaryCard(
          title: 'Cancelled',
          value: '$cancelled',
          icon: Icons.cancel,
          color: Colors.red,
        ),
      );
    }
    if (noShow > 0) {
      cards.add(
        _buildSummaryCard(
          title: 'No Show',
          value: '$noShow',
          icon: Icons.person_off,
          color: Colors.grey,
        ),
      );
    }

    return GridView.count(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      crossAxisCount: _isWeb ? 4 : 2,
      crossAxisSpacing: 12,
      mainAxisSpacing: 12,
      childAspectRatio: 1.5,
      children: cards,
    );
  }

  Widget _buildSummaryCard({
    required String title,
    required String value,
    IconData? icon,
    String? iconText,
    required Color color,
    bool hideIconTextOnMobile = false,
  }) {
    final hasIconText = iconText != null;
    final shouldShowIcon = !(hasIconText && hideIconTextOnMobile);

    return _card(
      padding: 12,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (shouldShowIcon)
            hasIconText
                ? Text(
                    iconText,
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                      color: color,
                    ),
                  )
                : Icon(icon ?? Icons.bar_chart, color: color, size: 24),
          if (shouldShowIcon) const SizedBox(height: 4),
          Text(
            value,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: color,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 2),
          Text(
            title,
            style: TextStyle(
              fontSize: 10,
              color: _isDark ? Colors.white60 : Colors.grey[600],
            ),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  // ============================================================
  // CHART (scrolls horizontally when there are many days)
  // ============================================================
  Widget _buildChart() {
    if (_chartData.isEmpty) {
      return _card(
        padding: 20,
        child: Column(
          children: [
            _cardTitle(Icons.show_chart, 'Appointments Trend'),
            const SizedBox(height: 20),
            Container(
              height: 150,
              alignment: Alignment.center,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.insert_chart_outlined,
                    size: 48,
                    color: _isDark ? Colors.white70 : Colors.grey[300],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'No data available for chart',
                    style: TextStyle(
                      color: _isDark ? Colors.white70 : Colors.grey[500],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final maxValue =
        _chartData.fold<int>(0, (max, item) {
          final val = _asInt(item['count']);
          return val > max ? val : max;
        }) +
        1;

    final labelColor = _isDark ? Colors.white70 : Colors.grey;
    final n = _chartData.length;

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardTitle(
            Icons.show_chart,
            'Appointments Trend',
            trailing: '$n ${n == 1 ? 'day' : 'days'}',
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 150,
            child: LayoutBuilder(
              builder: (context, constraints) {
                const slotWidth = 36.0;
                final needed = n * slotWidth;
                final overflowing = needed > constraints.maxWidth;
                final width = overflowing ? needed : constraints.maxWidth;

                final chart = SizedBox(
                  width: width,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: _chartData.map((item) {
                      final count = _asInt(item['count']);
                      final date = item['date']?.toString() ?? '';
                      final height = (count / maxValue) * 110;

                      return Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            Text(
                              '$count',
                              style: TextStyle(fontSize: 9, color: labelColor),
                            ),
                            const SizedBox(height: 2),
                            Container(
                              height: height > 0 ? height : 2,
                              width: 16,
                              decoration: BoxDecoration(
                                gradient: const LinearGradient(
                                  colors: [
                                    AppTheme.primary,
                                    AppTheme.primaryLight,
                                  ],
                                ),
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              _formatDateLabel(date),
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
          ),
        ],
      ),
    );
  }

  String _formatDateLabel(String date) {
    final parts = date.split('-');
    if (parts.length == 3) {
      return '${parts[2]}/${parts[1]}';
    }
    return date;
  }

  // ============================================================
  // SERVICE STATS
  // ============================================================
  Widget _buildServiceStats() {
    if (_serviceStats.isEmpty) {
      return const SizedBox.shrink();
    }

    final totalServiceCount = _serviceStats.fold<int>(
      0,
      (sum, item) => sum + _asInt(item['count']),
    );

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardTitle(
            Icons.content_cut,
            'Service Statistics',
            trailing:
                '${_serviceStats.length} ${_serviceStats.length == 1 ? 'service' : 'services'}',
          ),
          const SizedBox(height: 12),
          ..._serviceStats.take(5).map((item) {
            final service = item['service']?.toString() ?? 'Unknown';
            final count = _asInt(item['count']);

            final percentage = totalServiceCount > 0
                ? (count / totalServiceCount * 100).toStringAsFixed(1)
                : '0.0';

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
                        widthFactor: totalServiceCount > 0
                            ? (count / totalServiceCount).clamp(0.0, 1.0)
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
          if (_serviceStats.length > 5)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Center(
                child: Text(
                  '+ ${_serviceStats.length - 5} more services',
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
  // EMPLOYEE STATS (Owner only)
  // ============================================================
  Widget _buildBarberStats() {
    if (_barberStats.isEmpty) {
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
                '${_barberStats.length} ${_barberStats.length == 1 ? 'employee' : 'employees'}',
          ),
          const SizedBox(height: 12),
          ..._barberStats.map((item) {
            final name = item['barber_name']?.toString() ?? 'Unknown';
            final count = _asInt(item['count']);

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
                        Text(
                          '$count ${count == 1 ? 'appointment' : 'appointments'}',
                          style: TextStyle(
                            fontSize: 11,
                            color: _isDark ? Colors.white70 : Colors.grey[500],
                          ),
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
                    child: Text(
                      '$count',
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: AppTheme.primary,
                      ),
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
  // REPORT TABLE
  // ============================================================
  Widget _buildReportTable() {
    if (_reportData.isEmpty) {
      return _card(
        padding: 32,
        child: SizedBox(
          width: double.infinity,
          child: Column(
            children: [
              Icon(
                Icons.assignment_outlined,
                size: 48,
                color: _isDark ? Colors.white70 : Colors.grey[300],
              ),
              const SizedBox(height: 8),
              Text(
                'No appointments found',
                style: TextStyle(
                  color: _isDark ? Colors.white70 : Colors.grey[500],
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Card(
      elevation: 2,
      color: _isDark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: _isDark ? Colors.grey[800]! : Colors.grey[200]!,
          width: 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: _cardTitle(
              Icons.table_chart,
              'Appointment Details',
              trailing:
                  '${_reportData.length} ${_reportData.length == 1 ? 'record' : 'records'}',
            ),
          ),
          const Divider(),
          SizedBox(
            height: 400,
            child: ListView.builder(
              itemCount: _reportData.length,
              itemBuilder: (context, index) {
                final item = _reportData[index];
                final status = item['status']?.toString() ?? 'pending';
                Color statusColor;
                switch (status) {
                  case 'completed':
                    statusColor = Colors.green;
                    break;
                  case 'pending':
                  case 'confirmed':
                    statusColor = Colors.orange;
                    break;
                  case 'cancelled':
                    statusColor = Colors.red;
                    break;
                  case 'no_show':
                    statusColor = Colors.grey;
                    break;
                  default:
                    statusColor = Colors.blue;
                }

                return Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          SizedBox(
                            width: 78,
                            child: Text(
                              item['appointment_date']?.toString() ?? '',
                              style: TextStyle(
                                fontSize: 11,
                                color: _isDark
                                    ? Colors.white60
                                    : Colors.grey[600],
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            flex: 2,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item['customer_name']?.toString() ??
                                      'Unknown',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w500,
                                    color: _isDark
                                        ? Colors.white
                                        : Colors.black87,
                                  ),
                                ),
                                Text(
                                  item['service_name']?.toString() ?? '',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 10,
                                    color: _isDark
                                        ? Colors.white70
                                        : Colors.grey[500],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 100,
                            child: Text(
                              _formatPrice(item['price'] ?? 0),
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: AppTheme.primary,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: statusColor.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              status.replaceAll('_', ' ').toUpperCase(),
                              style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w600,
                                color: statusColor,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (index < _reportData.length - 1)
                        const Divider(height: 8),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
