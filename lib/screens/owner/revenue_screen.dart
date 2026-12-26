// lib/screens/owner/revenue_screen.dart

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_application_1/extensions/context_extensions.dart';
import 'package:flutter_application_1/theme/app_theme.dart';
import 'package:flutter_application_1/services/currency_service.dart';
import 'package:flutter_application_1/services/timezone_service.dart';

/// Error whose message is safe to show to the user.
class _RevenueError implements Exception {
  final String message;
  const _RevenueError(this.message);
  @override
  String toString() => message;
}

class RevenueScreen extends StatefulWidget {
  final String? salonId;
  final String role; // 'owner', 'barber'

  const RevenueScreen({super.key, this.salonId, required this.role});

  @override
  State<RevenueScreen> createState() => _RevenueScreenState();
}

class _RevenueScreenState extends State<RevenueScreen> {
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

  // ==================== REVENUE (double precision) ====================
  double _todayRevenue = 0.0;
  double _weekRevenue = 0.0;
  double _monthRevenue = 0.0;
  double _totalRevenue = 0.0;

  int _todayAppointments = 0;
  int _weekAppointments = 0;
  int _monthAppointments = 0;
  int _totalAppointments = 0;

  // Chart data: [{'label': String, 'revenue': double}]
  List<Map<String, dynamic>> _dailyRevenue = [];
  List<Map<String, dynamic>> _weeklyRevenue = [];
  List<Map<String, dynamic>> _monthlyRevenue = [];
  String _bestMonthText = 'No data';

  bool _isLoading = true;
  bool _hasData = false;
  bool _infoLoaded = false;
  String? _errorMessage;
  String _selectedPeriod = 'Today'; // Today, Week, Month
  String? _salonName;

  // Stale-response guard
  int _loadSeq = 0;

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
  // HELPERS
  // ============================================================
  double _asDouble(dynamic v) {
    if (v is num) return v.toDouble();
    if (v is String) return double.tryParse(v) ?? 0.0;
    return 0.0;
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
    if (e is _RevenueError) return e.message;
    return 'Could not load revenue. Please check your connection and try again.';
  }

  String _formatPrice(dynamic price) {
    return _currencyService.format(
      price: price,
      currencyCode: _effectiveCurrencyCode,
    );
  }

  /// Compact price ("Rs1.5k")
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

  String _ymd(DateTime d) => DateFormat('yyyy-MM-dd').format(d);
  String _ym(DateTime d) => DateFormat('yyyy-MM').format(d);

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
      if (from > 200000) break; // safety stop
    }
    return all;
  }

  // ============================================================
  // LOAD DATA
  // ============================================================

  /// Returns true on success (or when superseded by a newer load).
  /// [showLoader] = full-screen spinner. Otherwise old data stays on screen.
  Future<bool> _loadData({bool showLoader = true}) async {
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
        throw const _RevenueError('Please login to view revenue');
      }

      final role = widget.role;
      if (role != 'owner' && role != 'barber') {
        throw const _RevenueError('Revenue is not available for this account');
      }

      int? salonIdInt;
      if (widget.salonId != null && widget.salonId!.isNotEmpty) {
        salonIdInt = int.tryParse(widget.salonId!);
        if (salonIdInt == null) {
          throw const _RevenueError('Invalid business ID');
        }
      }
      if (role == 'owner' && salonIdInt == null) {
        throw const _RevenueError('No business selected');
      }

      // STEP 1: business info + user timezone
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

      // STEP 2: all completed appointments (paged) - everything is computed here
      final isOwner = role == 'owner';
      final uid = currentUser.id;
      final sid = salonIdInt;

      final rows = await _fetchAll((from, to) {
        var q = supabase
            .from('appointments')
            .select('appointment_date, price')
            .eq('status', 'completed');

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

      final now = _salonNowFor(newTimezone ?? _salonTimezone);
      final result = _compute(rows, now);

      if (!mounted) return true;
      setState(() {
        if (newName != null) _salonName = newName;
        if (newCurrency != null) _salonCurrencyCode = newCurrency;
        if (newTimezone != null) _salonTimezone = newTimezone;
        if (userTz != null) {
          _userTimezone = userTz;
          _infoLoaded = true;
        }

        _todayRevenue = result.todayRevenue;
        _todayAppointments = result.todayCount;
        _weekRevenue = result.weekRevenue;
        _weekAppointments = result.weekCount;
        _monthRevenue = result.monthRevenue;
        _monthAppointments = result.monthCount;
        _totalRevenue = result.totalRevenue;
        _totalAppointments = result.totalCount;

        _dailyRevenue = result.daily;
        _weeklyRevenue = result.weekly;
        _monthlyRevenue = result.monthly;
        _bestMonthText = result.bestMonth;

        _hasData = true;
        _errorMessage = null;
        _isLoading = false;
      });
      return true;
    } catch (e) {
      debugPrint('Revenue load error: $e');
      if (!mounted) return true;
      if (seq != _loadSeq) return true;

      final message = _friendlyError(e);
      if (!showLoader && _hasData) {
        // refresh failed: keep the numbers that are on screen
        _snack(message);
      } else {
        setState(() {
          _errorMessage = message;
          _hasData = false;
          _isLoading = false;
        });
      }
      return false;
    }
  }

  // ============================================================
  // COMPUTE (revenue = COMPLETED appointments only)
  // ============================================================
  _RevenueResult _compute(List<Map<String, dynamic>> rows, DateTime now) {
    final today = DateTime(now.year, now.month, now.day);
    final todayStr = _ymd(today);
    final weekStart = DateTime(
      today.year,
      today.month,
      today.day - (today.weekday - 1),
    );
    final weekStartStr = _ymd(weekStart);
    final monthStartStr = _ymd(DateTime(today.year, today.month, 1));

    final res = _RevenueResult();

    final dayMap = <String, double>{};
    final weekMap = <String, double>{};
    final monthMap = <String, double>{};

    for (final item in rows) {
      final date = item['appointment_date']?.toString();
      if (date == null || date.length < 10) continue;
      final price = _asDouble(item['price']);

      res.totalRevenue += price;
      res.totalCount++;

      if (date == todayStr) {
        res.todayRevenue += price;
        res.todayCount++;
      }
      if (date.compareTo(weekStartStr) >= 0) {
        res.weekRevenue += price;
        res.weekCount++;
      }
      if (date.compareTo(monthStartStr) >= 0) {
        res.monthRevenue += price;
        res.monthCount++;
      }

      dayMap[date.substring(0, 10)] =
          (dayMap[date.substring(0, 10)] ?? 0.0) + price;
      monthMap[date.substring(0, 7)] =
          (monthMap[date.substring(0, 7)] ?? 0.0) + price;

      final d = DateTime.tryParse(date.substring(0, 10));
      if (d != null) {
        final wk = _ymd(DateTime(d.year, d.month, d.day - (d.weekday - 1)));
        weekMap[wk] = (weekMap[wk] ?? 0.0) + price;
      }
    }

    // Last 7 days (days without revenue are shown as 0)
    for (var i = 6; i >= 0; i--) {
      final d = DateTime(today.year, today.month, today.day - i);
      final key = _ymd(d);
      res.daily.add({'label': key, 'revenue': dayMap[key] ?? 0.0});
    }

    // Last 8 weeks (Monday-based)
    for (var i = 7; i >= 0; i--) {
      final d = DateTime(
        weekStart.year,
        weekStart.month,
        weekStart.day - 7 * i,
      );
      final key = _ymd(d);
      res.weekly.add({'label': key, 'revenue': weekMap[key] ?? 0.0});
    }

    // Last 12 months
    for (var i = 11; i >= 0; i--) {
      final d = DateTime(today.year, today.month - i, 1);
      final key = _ym(d);
      res.monthly.add({'label': key, 'revenue': monthMap[key] ?? 0.0});
    }

    // Best month (all time)
    if (monthMap.isNotEmpty) {
      String? bestKey;
      double bestVal = -1;
      monthMap.forEach((k, v) {
        if (v > bestVal) {
          bestVal = v;
          bestKey = k;
        }
      });
      if (bestKey != null) {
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
        final parts = bestKey!.split('-');
        final m = parts.length == 2 ? int.tryParse(parts[1]) : null;
        final label = (m != null && m >= 1 && m <= 12)
            ? '${months[m - 1]} ${parts[0]}'
            : bestKey!;
        res.bestMonth = '$label (${_formatPrice(bestVal)})';
      }
    }

    return res;
  }

  Future<void> _pullToRefresh() async {
    await _loadData(showLoader: false);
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
              widget.role == 'barber' ? 'My Revenue' : 'Revenue',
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
              'Loading revenue data...',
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
    // Scrollbar + ScrollView span the FULL screen width (scrollbar sits at the
    // far-right edge). The 1200px max-width centering is applied INSIDE the
    // scroll view via horizontal padding.
    return LayoutBuilder(
      builder: (context, constraints) {
        final double side = ((constraints.maxWidth - 1200) / 2).clamp(
          0.0,
          double.infinity,
        );

        return Scrollbar(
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
              padding: EdgeInsets.symmetric(
                horizontal: side + 24,
                vertical: 24,
              ),
              child: _buildContent(),
            ),
          ),
        );
      },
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
        if (_isDifferentTimezone) _buildTimezoneInfoBanner(),
        if (_isDifferentTimezone) const SizedBox(height: 12),
        _buildPeriodSelector(),
        const SizedBox(height: 16),
        _buildRevenueStats(),
        const SizedBox(height: 16),
        _buildRevenueChart(),
        const SizedBox(height: 16),
        _buildAppointmentsStats(),
        const SizedBox(height: 16),
        _buildAdditionalInfo(),
      ],
    );
  }

  // ============================================================
  // SHARED CARD WIDGET
  // ============================================================
  Widget _card({required Widget child, double elevation = 2}) {
    return Card(
      elevation: elevation,
      color: _isDark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(padding: const EdgeInsets.all(20), child: child),
    );
  }

  Widget _cardHeader(
    IconData icon,
    Color iconColor,
    String title, {
    String? trailing,
  }) {
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: iconColor.withValues(alpha: 0.1),
            shape: BoxShape.circle,
          ),
          child: Icon(icon, color: iconColor),
        ),
        const SizedBox(width: 12),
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
              fontSize: 12,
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
                  'All revenue is shown in the business timezone. Your timezone: ${_getUserTimezoneDisplay()}',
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
    const periods = ['Today', 'Week', 'Month'];

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: _isDark ? const Color(0xFF2A2A2A) : Colors.grey[100],
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: _isDark ? Colors.grey[700]! : Colors.grey[200]!,
        ),
      ),
      child: Row(
        children: periods.map((period) {
          final isSelected = _selectedPeriod == period;
          return Expanded(
            child: GestureDetector(
              onTap: () => setState(() => _selectedPeriod = period),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 10),
                decoration: BoxDecoration(
                  color: isSelected
                      ? (_isDark ? const Color(0xFF1E1E1E) : Colors.white)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                  boxShadow: isSelected
                      ? [
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: _isDark ? 0.3 : 0.1,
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
                      color: isSelected
                          ? AppTheme.primary
                          : (_isDark ? Colors.white60 : Colors.grey[600]),
                    ),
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
  // REVENUE STATS
  // ============================================================
  Widget _buildRevenueStats() {
    double revenue = 0.0;
    int appointments = 0;
    String periodLabel = '';

    switch (_selectedPeriod) {
      case 'Week':
        revenue = _weekRevenue;
        appointments = _weekAppointments;
        periodLabel = 'This Week';
        break;
      case 'Month':
        revenue = _monthRevenue;
        appointments = _monthAppointments;
        periodLabel = 'This Month';
        break;
      case 'Today':
      default:
        revenue = _todayRevenue;
        appointments = _todayAppointments;
        periodLabel = 'Today';
    }

    return _card(
      elevation: 3,
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                periodLabel,
                style: TextStyle(
                  fontSize: 14,
                  color: _isDark ? Colors.white60 : Colors.grey[600],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: Colors.green.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: Colors.green.withValues(alpha: 0.2),
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.trending_up,
                      size: 14,
                      color: Colors.green,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '+$appointments',
                      style: TextStyle(
                        fontSize: 12,
                        color: _isDark ? Colors.green[300] : Colors.green,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _formatPrice(revenue),
                    style: TextStyle(
                      fontSize: 32,
                      fontWeight: FontWeight.bold,
                      color: _isDark ? Colors.white : AppTheme.primary,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '$appointments ${appointments == 1 ? 'appointment' : 'appointments'} completed',
            style: TextStyle(
              fontSize: 14,
              color: _isDark ? Colors.white60 : Colors.grey[600],
            ),
          ),
        ],
      ),
    );
  }

  // ============================================================
  // REVENUE CHART
  // ============================================================
  Widget _buildRevenueChart() {
    List<Map<String, dynamic>> data;
    String title;

    switch (_selectedPeriod) {
      case 'Week':
        data = _weeklyRevenue;
        title = 'Weekly Revenue (Last 8 Weeks)';
        break;
      case 'Month':
        data = _monthlyRevenue;
        title = 'Monthly Revenue (Last 12 Months)';
        break;
      case 'Today':
      default:
        data = _dailyRevenue;
        title = 'Daily Revenue (Last 7 Days)';
    }

    final hasRevenue = data.any((e) => _asDouble(e['revenue']) > 0);

    if (data.isEmpty || !hasRevenue) {
      return _card(
        child: Column(
          children: [
            _cardHeader(
              Icons.show_chart,
              _isDark ? Colors.white : AppTheme.primary,
              title,
            ),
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
                    color: _isDark ? Colors.white30 : Colors.grey[300],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'No revenue data available',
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

    double maxValue = data.fold<double>(0.0, (max, item) {
      final val = _asDouble(item['revenue']);
      return val > max ? val : max;
    });
    if (maxValue == 0) maxValue = 1.0;
    final chartMax = maxValue * 1.1; // 10% headroom

    final labelColor = _isDark ? Colors.white60 : Colors.grey[600];

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardHeader(
            Icons.show_chart,
            _isDark ? Colors.white : AppTheme.primary,
            title,
          ),
          const SizedBox(height: 16),
          SizedBox(
            height: 200,
            child: LayoutBuilder(
              builder: (context, constraints) {
                const slotWidth = 44.0;
                final needed = data.length * slotWidth;
                final overflowing = needed > constraints.maxWidth;
                final width = overflowing ? needed : constraints.maxWidth;

                final chart = SizedBox(
                  width: width,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: data.map((item) {
                      final value = _asDouble(item['revenue']);
                      final label = item['label']?.toString() ?? '';
                      final height = (value / chartMax) * 150;

                      return Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            Text(
                              _formatCompactPrice(value),
                              style: TextStyle(fontSize: 10, color: labelColor),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 4),
                            Container(
                              height: height > 0 ? height : 2,
                              width: 20,
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  colors: [
                                    _isDark ? Colors.white : AppTheme.primary,
                                    _isDark
                                        ? Colors.white60
                                        : const Color(0xFFFF8A9F),
                                  ],
                                ),
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              _formatLabel(label),
                              style: TextStyle(fontSize: 10, color: labelColor),
                              maxLines: 1,
                              overflow: TextOverflow.clip,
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

  /// 'yyyy-MM-dd' -> 'dd/MM', 'yyyy-MM' -> 'Jan'
  String _formatLabel(String label) {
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
    final parts = label.split('-');
    if (parts.length == 3) {
      return '${parts[2]}/${parts[1]}';
    }
    if (parts.length == 2) {
      final m = int.tryParse(parts[1]);
      if (m != null && m >= 1 && m <= 12) return months[m - 1];
    }
    return label;
  }

  // ============================================================
  // APPOINTMENTS STATS
  // ============================================================
  Widget _buildAppointmentsStats() {
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardHeader(
            Icons.calendar_month,
            Colors.blue,
            'Appointments Summary',
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: _buildStatItem(
                  label: 'Today',
                  value: '$_todayAppointments',
                  color: Colors.blue,
                ),
              ),
              Expanded(
                child: _buildStatItem(
                  label: 'This Week',
                  value: '$_weekAppointments',
                  color: Colors.orange,
                ),
              ),
              Expanded(
                child: _buildStatItem(
                  label: 'This Month',
                  value: '$_monthAppointments',
                  color: Colors.green,
                ),
              ),
              Expanded(
                child: _buildStatItem(
                  label: 'Total',
                  value: '$_totalAppointments',
                  color: Colors.purple,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStatItem({
    required String label,
    required String value,
    required Color color,
  }) {
    return Column(
      children: [
        Text(
          value,
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.bold,
            color: color,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          label,
          style: TextStyle(
            fontSize: 12,
            color: _isDark ? Colors.white60 : Colors.grey[600],
          ),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  // ============================================================
  // ADDITIONAL INFO
  // ============================================================
  Widget _buildAdditionalInfo() {
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardHeader(Icons.info_outline, Colors.purple, 'Revenue Summary'),
          const SizedBox(height: 16),
          _buildInfoRow('Total Revenue', _formatPrice(_totalRevenue)),
          const Divider(),
          _buildInfoRow('Total Appointments', '$_totalAppointments'),
          const Divider(),
          _buildInfoRow(
            'Average per Appointment',
            _totalAppointments > 0
                ? _formatPrice(_totalRevenue / _totalAppointments)
                : _formatPrice(0),
          ),
          const Divider(),
          _buildInfoRow('Best Month', _bestMonthText),
        ],
      ),
    );
  }

  Widget _buildInfoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Flexible(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 14,
                color: _isDark ? Colors.white60 : Colors.grey[600],
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              value,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: _isDark ? Colors.white : Colors.black87,
              ),
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.end,
            ),
          ),
        ],
      ),
    );
  }
}

/// Computed numbers for the screen.
class _RevenueResult {
  double todayRevenue = 0.0;
  double weekRevenue = 0.0;
  double monthRevenue = 0.0;
  double totalRevenue = 0.0;
  int todayCount = 0;
  int weekCount = 0;
  int monthCount = 0;
  int totalCount = 0;
  final List<Map<String, dynamic>> daily = [];
  final List<Map<String, dynamic>> weekly = [];
  final List<Map<String, dynamic>> monthly = [];
  String bestMonth = 'No data';
}
