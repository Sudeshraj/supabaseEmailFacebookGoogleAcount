import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:intl/intl.dart';
import '../../services/notification_service.dart';
import '../../services/timezone_service.dart';
import '../../widgets/customer_choice_dialog.dart';
import '../../extensions/context_extensions.dart';
import '../../theme/app_theme.dart';

// =====================================================================
// BARBER LEAVES
//
// TIME MODEL
//  - A leave DATE (barber_leaves.leave_date) is a plain SALON-local date.
//    There is NO timezone conversion of dates (the old "UTC date -> local
//    date" conversion moved the date by +1 day in timezones east of UTC).
//  - Half-day / short-leave TIMES are recurring UTC TIME values (reference
//    date 2024-01-01) of the salon's own wall-clock time.
//  - Appointment times belong to a real date, so they are converted with
//    that date (DST-correct), never with the recurring reference date.
//  - "Today" and the date pickers use the SALON's today, not the phone's.
//  - The salon timezone must be really loaded: with a guessed timezone the
//    leave times would be shown and SAVED wrong (error + Retry instead).
//
// BOOKINGS OF A LEAVE (all decided by the database)
//  - get_leave_affected_appointments(leave_id) lists the pending / confirmed
//    bookings that overlap the leave (half-day / short leave: only the
//    overlapping ones).
//  - is_barber_free_for(...)            another barber is free for a booking
//  - reassign_appointment_to_barber(..) moves a booking to that barber
//  - move_appointment_to_next_day(..)   same barber, first free day / time
//  - cancelling is an update of the booking; queue numbers are renumbered.
//  Approving a leave first asks what to do with the affected bookings.
//  "Handle later" keeps the leave approved; the "Affected bookings" button
//  of an approved leave opens the same decision again.
// =====================================================================

// ✅ Safe initial letter for an avatar placeholder
String _safeInitial(String? name) {
  final s = (name ?? '').trim();
  return s.isEmpty ? '?' : s[0].toUpperCase();
}

/// date-only value
DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

/// 'yyyy-MM-dd' of a date (plain salon-local date, no timezone maths)
String _dateKey(DateTime d) {
  return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

/// a database date ('2026-03-03') as a plain date (NO timezone conversion)
DateTime _dateFromDb(String s) {
  final d = DateTime.parse(s);
  return DateTime(d.year, d.month, d.day);
}

/// Minutes since midnight. An END time at 12:00 AM means 24:00 (midnight).
int _minOfDay(TimeOfDay t, {bool isEnd = false}) {
  final m = t.hour * 60 + t.minute;
  return (isEnd && m == 0) ? 1440 : m;
}

// ✅ Lets a built-in dialog (e.g. the date picker) scroll instead of
// overflowing when the browser viewport is very short (for example when
// DevTools is docked at the bottom). On normal viewports it does nothing.
class _ShortViewportGuard extends StatelessWidget {
  final Widget child;

  const _ShortViewportGuard({required this.child});

  @override
  Widget build(BuildContext context) {
    final double height = MediaQuery.of(context).size.height;
    if (height >= 420) return child;

    return SingleChildScrollView(
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: height),
        child: Center(child: child),
      ),
    );
  }
}

/// One affected booking in the decision dialog
class _AffectedRow {
  final String time;
  final String title;
  final bool isVip;
  final bool canReassign;

  const _AffectedRow({
    required this.time,
    required this.title,
    required this.isVip,
    required this.canReassign,
  });
}

/// Everything the decision needs about the bookings of one leave
class _LeaveImpact {
  final List<Map<String, dynamic>> affected;
  final List<Map<String, dynamic>> candidates; // other barbers
  final Map<int, Map<String, dynamic>> plan; // booking id -> free barber
  final Map<String, String> names; // customer id -> name

  const _LeaveImpact({
    required this.affected,
    required this.candidates,
    required this.plan,
    required this.names,
  });
}

class BarberLeavesScreen extends StatefulWidget {
  final String? salonId;

  const BarberLeavesScreen({super.key, this.salonId});

  @override
  State<BarberLeavesScreen> createState() => _BarberLeavesScreenState();
}

class _BarberLeavesScreenState extends State<BarberLeavesScreen> {
  // ✅ Default salon timezone (DB default — NOT user timezone!)
  static const String _kDefaultSalonTimezone = 'Asia/Colombo';

  final supabase = Supabase.instance.client;
  final NotificationService _notificationService = NotificationService();

  bool _isLoading = true;
  // set when the salon settings / leaves could not be loaded
  String? _loadError;
  List<Map<String, dynamic>> _barbers = [];
  List<Map<String, dynamic>> _leaves = [];
  Map<String, Map<String, dynamic>> _barberProfiles = {};

  // ============================================
  // ✅ TIMEZONE VARIABLES
  // ============================================
  String _salonTimezone = _kDefaultSalonTimezone;
  String _userTimezone = '';
  // true only after the salon row was really read (never guess the timezone)
  bool _salonLoaded = false;

  // Salon working hours (stored in UTC)
  String? _salonOpenTimeUtc;
  String? _salonCloseTimeUtc;
  List<Map<String, dynamic>> _holidays = [];
  // 'yyyy-MM-dd' -> holiday name (plain salon-local dates)
  Map<String, String> _holidayByDate = {};

  // Filters (plain salon-local date)
  DateTime? _selectedDate;
  String? _selectedBarberId;
  String _selectedStatus = 'all';
  String _selectedType = 'all';

  // ✅ Responsive variables (default values — safer than late)
  bool _isWeb = false;
  bool _isDark = false;

  // blocking loader (processing bookings)
  bool _loaderOpen = false;

  // ✅ Scroll Controller for web
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _initializeAndLoad();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final screenWidth = MediaQuery.sizeOf(context).width;
    _isWeb = screenWidth > 800;
    _isDark = context.isDarkMode;
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  // ============================================
  // ✅ INITIALIZE
  // ============================================
  Future<void> _initializeAndLoad() async {
    await TimezoneService.initialize();

    // the user's timezone (display reference only): saved setting first
    final prefs = await SharedPreferences.getInstance();
    _userTimezone =
        prefs.getString(TimezoneService.kUserTimezone) ??
        prefs.getString(TimezoneService.kCachedTimezone) ??
        TimezoneService.getCurrentTimezone();

    if (_userTimezone.isEmpty) {
      _userTimezone = _kDefaultSalonTimezone;
    }
    await TimezoneService.setTimezone(_userTimezone);

    debugPrint('✅ User timezone: $_userTimezone');

    await _loadData();
  }

  // ============================================
  // ✅ TIMEZONE HELPERS
  // ============================================

  String get _effectiveSalonTimezone =>
      _salonTimezone.isNotEmpty ? _salonTimezone : _kDefaultSalonTimezone;

  bool get _isSameTimezone {
    return _salonTimezone.isEmpty || _userTimezone.isEmpty
        ? true
        : _salonTimezone == _userTimezone;
  }

  /// The salon's today (plain date)
  DateTime get _salonToday {
    try {
      final n = TimezoneService.getNowInTimezone(_effectiveSalonTimezone);
      return DateTime(n.year, n.month, n.day);
    } catch (_) {
      final n = DateTime.now();
      return DateTime(n.year, n.month, n.day);
    }
  }

  /// A RECURRING UTC time (leave start / end) -> SALON local time
  String _formatUtcToSalonTime(String? utcTimeStr) {
    if (utcTimeStr == null || utcTimeStr.isEmpty) return '';

    try {
      return TimezoneService.utcToLocalTimeRecurringWithTimezone(
        utcTimeStr,
        _effectiveSalonTimezone,
      );
    } catch (e) {
      debugPrint('❌ Error formatting UTC to salon time: $e');
      return '--:--';
    }
  }

  /// A RECURRING UTC time -> USER timezone (reference only)
  String _formatUtcToUserTime(String? utcTimeStr) {
    if (utcTimeStr == null || utcTimeStr.isEmpty) return '';
    if (_isSameTimezone) return '';
    if (_userTimezone.isEmpty) return '';

    try {
      return TimezoneService.utcToLocalTimeRecurringWithTimezone(
        utcTimeStr,
        _userTimezone,
      );
    } catch (e) {
      debugPrint('❌ Error in _formatUtcToUserTime: $e');
      return '';
    }
  }

  /// An APPOINTMENT time (UTC TIME of a real date) -> salon time of THAT
  /// date (DST-correct; the recurring reference date would be wrong).
  String _formatApptTime(String? utcTime, String? dateStr) {
    if (utcTime == null ||
        utcTime.isEmpty ||
        dateStr == null ||
        dateStr.isEmpty) {
      return '';
    }
    try {
      final dt = TimezoneService.utcToLocalDateTimeForDateWithTimezone(
        utcTime,
        _dateFromDb(dateStr),
        _effectiveSalonTimezone,
      );
      return DateFormat('h:mm a').format(dt);
    } catch (e) {
      debugPrint('❌ Error formatting appointment time: $e');
      return '--:--';
    }
  }

  // ============================================
  // DATE HELPERS (plain salon-local dates)
  // ============================================

  String _formatDateForDisplay(DateTime date) {
    final months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    return '${months[date.month - 1]} ${date.day}, ${date.year}';
  }

  String _formatDateForPicker(DateTime date) {
    return DateFormat('EEEE, MMM d, yyyy').format(date);
  }

  /// a leave_date / holiday_date from the database -> display text
  String _formatLeaveDate(String? dbDate) {
    if (dbDate == null) return 'Unknown';
    try {
      return _formatDateForDisplay(_dateFromDb(dbDate));
    } catch (e) {
      debugPrint('Error formatting date: $e');
      return dbDate;
    }
  }

  bool _isHoliday(String dbDate) {
    try {
      return _holidayByDate.containsKey(_dateKey(_dateFromDb(dbDate)));
    } catch (_) {
      return false;
    }
  }

  String? _getHolidayName(String dbDate) {
    try {
      return _holidayByDate[_dateKey(_dateFromDb(dbDate))];
    } catch (_) {
      return null;
    }
  }

  /// is this leave today or later (salon time)?
  bool _isUpcoming(Map<String, dynamic> leave) {
    try {
      return !_dateFromDb(leave['leave_date'].toString())
          .isBefore(_salonToday);
    } catch (_) {
      return false;
    }
  }

  /// "Mar 3, 2026 · 9:00 AM - 1:00 PM" (salon time) / "· All day"
  String _leaveWhenText(Map<String, dynamic> leave) {
    final date = _formatLeaveDate(leave['leave_date']?.toString());
    final type = leave['leave_type']?.toString() ?? 'full_day';
    if (type == 'half_day' || type == 'short_leave') {
      final s = _formatUtcToSalonTime(leave['start_time']?.toString());
      final e = _formatUtcToSalonTime(leave['end_time']?.toString());
      if (s.isNotEmpty && e.isNotEmpty) return '$date · $s - $e';
    }
    return '$date · All day';
  }

  // ============================================
  // DATA LOADING
  // ============================================

  /// Reads the salon's timezone + hours. Returns true when the settings are
  /// known (loaded now, or loaded earlier and this refresh failed).
  Future<bool> _loadSalonSettings(int salonIdInt) async {
    try {
      final salonResponse = await supabase
          .from('salons')
          .select('open_time, close_time, timezone')
          .eq('id', salonIdInt)
          .maybeSingle();

      if (salonResponse == null) return _salonLoaded;

      _salonOpenTimeUtc = salonResponse['open_time'] as String?;
      _salonCloseTimeUtc = salonResponse['close_time'] as String?;

      final timezone = salonResponse['timezone'] as String?;
      if (timezone != null && timezone.isNotEmpty) {
        _salonTimezone = timezone;
      } else if (!_salonLoaded) {
        // the row exists but has no timezone: the database default applies
        _salonTimezone = _kDefaultSalonTimezone;
        debugPrint('⚠️ Salon TZ empty → default: $_kDefaultSalonTimezone');
      }

      _salonLoaded = true;
      debugPrint('✅ Salon timezone loaded: $_salonTimezone');
      return true;
    } catch (e) {
      debugPrint('❌ Error loading salon settings: $e');
      // keep earlier good settings on a failed refresh
      return _salonLoaded;
    }
  }

  Future<void> _loadData() async {
    if (!mounted) return;
    setState(() {
      _isLoading = true;
      _loadError = null;
    });

    try {
      if (widget.salonId == null) {
        if (!mounted) return;
        setState(() {
          _barbers = [];
          _leaves = [];
          _isLoading = false;
        });
        return;
      }

      final salonIdInt = int.tryParse(widget.salonId!);
      if (salonIdInt == null) {
        if (!mounted) return;
        setState(() => _isLoading = false);
        return;
      }

      final settingsOk = await _loadSalonSettings(salonIdInt);
      if (!settingsOk) {
        if (!mounted) return;
        setState(() {
          _barbers = [];
          _leaves = [];
          _loadError =
              'Could not load the salon settings (timezone and opening hours).\n\nPlease check your connection and try again.';
        });
        return;
      }

      final holidaysResponse = await supabase
          .from('salon_holidays')
          .select('holiday_date, name, description')
          .eq('salon_id', salonIdInt)
          .order('holiday_date', ascending: false);

      _holidays = List<Map<String, dynamic>>.from(holidaysResponse);
      final byDate = <String, String>{};
      for (final h in _holidays) {
        final d = h['holiday_date']?.toString();
        if (d == null || d.isEmpty) continue;
        try {
          byDate[_dateKey(_dateFromDb(d))] = (h['name'] ?? 'Holiday').toString();
        } catch (_) {}
      }
      _holidayByDate = byDate;

      final salonBarbersResponse = await supabase
          .from('salon_barbers')
          .select('''
            barber_id,
            profiles:barber_id (
                id,
                full_name,
                email,
                avatar_url,
                user_roles!inner (
                    status
                )
            )
        ''')
          .eq('salon_id', salonIdInt)
          .eq('status', 'active')
          .eq('profiles.user_roles.role_id', 2)
          .eq('profiles.user_roles.status', 'active');

      final List<Map<String, dynamic>> allProfiles = [];
      for (var entry in salonBarbersResponse) {
        final dynamic profileData = entry['profiles'];
        if (profileData != null) {
          final Map<String, dynamic> profile =
              Map<String, dynamic>.from(profileData);
          allProfiles.add(profile);
        }
      }

      _barbers = allProfiles.map<Map<String, dynamic>>((p) {
        return {
          'id': p['id']?.toString() ?? '',
          'name': p['full_name']?.toString() ?? 'Unknown',
          'email': p['email']?.toString() ?? '',
          'avatar': p['avatar_url']?.toString(),
        };
      }).toList();

      _barberProfiles = <String, Map<String, dynamic>>{};
      for (var profile in allProfiles) {
        final id = profile['id']?.toString() ?? '';
        if (id.isNotEmpty) {
          _barberProfiles[id] = profile;
        }
      }

      final barberIds = _barbers.map((b) => b['id'] as String).toList();

      if (barberIds.isNotEmpty) {
        await _loadLeavesWithFilters(barberIds);
      } else {
        _leaves = [];
      }
    } catch (e) {
      debugPrint('❌ Error loading data: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error: $e'),
            backgroundColor: _isDark ? Colors.red[800] : Colors.red,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _loadLeavesWithFilters(List<String> barberIds) async {
    try {
      if (widget.salonId == null) return;
      final salonIdInt = int.tryParse(widget.salonId!);
      if (salonIdInt == null) return;

      var query = supabase
          .from('barber_leaves')
          .select()
          .inFilter('barber_id', barberIds)
          .eq('salon_id', salonIdInt);

      if (_selectedBarberId != null) {
        query = query.eq('barber_id', _selectedBarberId!);
      }

      if (_selectedDate != null) {
        // leave_date is a plain salon-local date: compared as it is
        query = query.eq('leave_date', _dateKey(_selectedDate!));
      }

      if (_selectedStatus != 'all') {
        query = query.eq('status', _selectedStatus);
      }

      if (_selectedType != 'all') {
        query = query.eq('leave_type', _selectedType);
      }

      final leavesResponse = await query;
      var allLeaves = List<Map<String, dynamic>>.from(leavesResponse);

      allLeaves.sort((a, b) {
        final dateA = a['leave_date'] ?? '';
        final dateB = b['leave_date'] ?? '';
        return dateB.compareTo(dateA);
      });

      if (mounted) {
        setState(() {
          _leaves = allLeaves;
        });
      }
    } catch (e) {
      debugPrint('❌ Error loading leaves: $e');
      if (mounted) {
        setState(() {
          _leaves = [];
        });
      }
    }
  }

  Future<void> _applyFilters() async {
    if (!mounted) return;
    setState(() => _isLoading = true);

    try {
      final barberIds = _barbers.map((b) => b['id'] as String).toList();
      await _loadLeavesWithFilters(barberIds);
    } catch (e) {
      debugPrint('❌ Error applying filters: $e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _clearFilters() async {
    setState(() {
      _selectedBarberId = null;
      _selectedDate = null;
      _selectedStatus = 'all';
      _selectedType = 'all';
    });
    await _applyFilters();
  }

  // ============================================
  // ✅ SERVICE NAMES (BATCH QUERY - no N+1)
  // ============================================

  Future<Map<int, String>> _getServiceNamesForAppointments(
    List<int> appointmentIds,
  ) async {
    if (appointmentIds.isEmpty) return {};

    try {
      final response = await supabase
          .from('appointment_services')
          .select('appointment_id, service_name, services(name)')
          .inFilter('appointment_id', appointmentIds);

      final Map<int, List<String>> namesByAppointment = {};
      for (var item in response) {
        final apptId = item['appointment_id'] as int;
        final snapshotName = item['service_name'] as String?;
        final svc = item['services'] as Map?;
        final svcName = svc?['name'] as String?;

        final name = (snapshotName != null && snapshotName.isNotEmpty)
            ? snapshotName
            : (svcName ?? '');

        if (name.isNotEmpty) {
          namesByAppointment.putIfAbsent(apptId, () => []).add(name);
        }
      }

      return namesByAppointment.map(
        (k, v) => MapEntry(k, v.join(', ')),
      );
    } catch (e) {
      debugPrint('❌ Error getting service names: $e');
      return {};
    }
  }

  Future<String> _getServiceNameForAppointment(int appointmentId) async {
    final names = await _getServiceNamesForAppointments([appointmentId]);
    return names[appointmentId] ?? 'Unknown Service';
  }

  // ============================================
  // SMALL UI HELPERS
  // ============================================

  void _showSnack(String message, {Color? color, int seconds = 3}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: color ?? (_isDark ? Colors.green[800] : Colors.green),
        duration: Duration(seconds: seconds),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _showErrorSnack(String message) {
    _showSnack(message, color: _isDark ? Colors.red[800] : Colors.red, seconds: 4);
  }

  void _showLoader() {
    if (!mounted || _loaderOpen) return;
    _loaderOpen = true;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => PopScope(
        canPop: false,
        child: Center(
          child: CircularProgressIndicator(color: AppTheme.primary),
        ),
      ),
    ).then((_) => _loaderOpen = false);
  }

  void _hideLoader() {
    if (!_loaderOpen) return;
    _loaderOpen = false;
    if (mounted) Navigator.of(context, rootNavigator: true).pop();
  }

  // ============================================
  // ✅ BOOKINGS OF A LEAVE (database does the work)
  // ============================================

  /// The pending / confirmed bookings that overlap the leave.
  /// Returns null when the database could not be asked.
  Future<List<Map<String, dynamic>>?> _loadAffectedAppointments(
    int leaveId,
  ) async {
    try {
      final rows = await supabase.rpc(
        'get_leave_affected_appointments',
        params: {'p_leave_id': leaveId},
      );
      return (rows as List)
          .map((r) => Map<String, dynamic>.from(r as Map))
          .toList();
    } catch (e) {
      debugPrint('❌ Error loading affected appointments: $e');
      return null;
    }
  }

  /// The other barbers who take appointments (desk-only staff excluded).
  /// Whether they are really free is decided per booking by the database.
  Future<List<Map<String, dynamic>>> _loadCandidateBarbers(
    String excludeBarberId,
  ) async {
    try {
      final salonIdInt = int.tryParse(widget.salonId ?? '');
      if (salonIdInt == null) return [];

      final rows = await supabase
          .from('salon_barbers')
          .select('barber_id, profiles:barber_id (full_name)')
          .eq('salon_id', salonIdInt)
          .eq('status', 'active')
          .eq('takes_appointments', true);

      final list = <Map<String, dynamic>>[];
      for (final r in rows) {
        final id = r['barber_id']?.toString() ?? '';
        if (id.isEmpty || id == excludeBarberId) continue;
        final p = r['profiles'];
        var name = 'Another barber';
        if (p is Map && p['full_name'] != null) {
          name = p['full_name'].toString();
        }
        list.add({'barber_id': id, 'name': name});
      }
      return list;
    } catch (e) {
      debugPrint('❌ Error loading candidate barbers: $e');
      return [];
    }
  }

  /// The first other barber who is free for this booking (database check:
  /// schedule, breaks, leave, other bookings, salon hours).
  Future<Map<String, dynamic>?> _findFreeBarber(
    Map<String, dynamic> appointment,
    List<Map<String, dynamic>> candidates, {
    Set<String> exclude = const {},
  }) async {
    final salonIdInt = int.tryParse(widget.salonId ?? '');
    if (salonIdInt == null) return null;

    final list = candidates
        .where((c) => !exclude.contains(c['barber_id']))
        .toList();
    if (list.isEmpty) return null;

    final results = await Future.wait(
      list.map((c) async {
        try {
          final free = await supabase.rpc(
            'is_barber_free_for',
            params: {
              'p_barber_id': c['barber_id'],
              'p_salon_id': salonIdInt,
              'p_date': appointment['appointment_date'].toString(),
              'p_start': appointment['start_time'],
              'p_end': appointment['end_time'],
            },
          );
          return free == true;
        } catch (e) {
          debugPrint('⚠️ is_barber_free_for failed: $e');
          return false;
        }
      }),
    );

    for (var i = 0; i < list.length; i++) {
      if (results[i]) return list[i];
    }
    return null;
  }

  Future<Map<String, String>> _loadCustomerNames(List<String> ids) async {
    if (ids.isEmpty) return {};
    try {
      final rows = await supabase
          .from('profiles')
          .select('id, full_name')
          .inFilter('id', ids);
      final map = <String, String>{};
      for (final r in rows) {
        final id = r['id']?.toString();
        if (id != null) map[id] = (r['full_name'] ?? '').toString();
      }
      return map;
    } catch (e) {
      debugPrint('⚠️ Could not load customer names: $e');
      return {};
    }
  }

  /// Affected bookings + who could take them + customer names.
  /// null = the database could not be asked.
  Future<_LeaveImpact?> _prepareImpact(Map<String, dynamic> leave) async {
    final leaveId = (leave['id'] as num).toInt();
    final barberId = leave['barber_id'] as String;

    final affected = await _loadAffectedAppointments(leaveId);
    if (affected == null) return null;
    if (affected.isEmpty) {
      return const _LeaveImpact(
        affected: [],
        candidates: [],
        plan: {},
        names: {},
      );
    }

    final candidates = await _loadCandidateBarbers(barberId);

    final plan = <int, Map<String, dynamic>>{};
    await Future.wait(
      affected.map((a) async {
        final b = await _findFreeBarber(a, candidates);
        if (b != null) plan[(a['id'] as num).toInt()] = b;
      }),
    );

    final customerIds = affected
        .map((a) => a['customer_id']?.toString())
        .whereType<String>()
        .toSet()
        .toList();
    final names = await _loadCustomerNames(customerIds);

    return _LeaveImpact(
      affected: affected,
      candidates: candidates,
      plan: plan,
      names: names,
    );
  }

  /// Asks what to do with the affected bookings.
  /// 'reassign' | 'next_day' | 'cancel' | 'one_by_one' | 'later' | null
  Future<String?> _chooseDecision(
    Map<String, dynamic> leave,
    _LeaveImpact impact, {
    required bool allowLater,
  }) {
    final rows = impact.affected.map((a) {
      final id = (a['id'] as num).toInt();
      final date = a['appointment_date']?.toString();
      final start = _formatApptTime(a['start_time']?.toString(), date);
      final end = _formatApptTime(a['end_time']?.toString(), date);
      final name = impact.names[a['customer_id']?.toString()] ?? '';
      final number = (a['booking_number'] ?? '').toString();
      return _AffectedRow(
        time: '$start - $end',
        title: [
          if (number.isNotEmpty) '#$number',
          if (name.isNotEmpty) name,
        ].join(' · '),
        isVip: a['is_vip'] == true,
        canReassign: impact.plan.containsKey(id),
      );
    }).toList();

    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => _LeaveImpactDialog(
        isDark: _isDark,
        leaveText: _leaveWhenText(leave),
        barberName:
            (_barberProfiles[leave['barber_id']]?['full_name'] ?? 'The barber')
                .toString(),
        rows: rows,
        reassignCount: impact.plan.length,
        allowLater: allowLater,
      ),
    );
  }

  Future<bool> _confirmCancelAll(int count) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: _isDark ? const Color(0xFF1E1E1E) : Colors.white,
        title: Text(
          'Cancel $count booking${count == 1 ? '' : 's'}?',
          style: TextStyle(color: _isDark ? Colors.white : Colors.black87),
        ),
        content: Text(
          'The customers will be notified that their booking was cancelled '
          'because of the barber leave.',
          style: TextStyle(color: _isDark ? Colors.white70 : Colors.black87),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Back'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            child: const Text('Cancel bookings'),
          ),
        ],
      ),
    );
    return ok == true;
  }

  // ---------- one booking: reassign / move / cancel ----------

  Future<bool> _reassignOne(
    Map<String, dynamic> appointment,
    Map<String, dynamic> barber,
  ) async {
    final id = (appointment['id'] as num).toInt();
    final res = await supabase.rpc(
      'reassign_appointment_to_barber',
      params: {'p_appointment_id': id, 'p_new_barber_id': barber['barber_id']},
    );
    if (res is! Map || res['success'] != true) {
      debugPrint('⚠️ Reassign failed: ${res is Map ? res['message'] : res}');
      return false;
    }

    final customerId = appointment['customer_id'];
    if (customerId != null) {
      try {
        final date = appointment['appointment_date']?.toString();
        await _notificationService.sendAppointmentReassigned(
          customerId: customerId,
          newBarberName: barber['name'],
          appointmentDate: _formatLeaveDate(date),
          appointmentTime: _formatApptTime(
            appointment['start_time']?.toString(),
            date,
          ),
          appointmentId: id,
          bookingNumber: appointment['booking_number'] ?? '',
        );
      } catch (e) {
        debugPrint('⚠️ Notification failed: $e');
      }
    }
    return true;
  }

  /// Reassign with the planned barber; if he is no longer free (an earlier
  /// reassignment took the time) look for another free barber once.
  Future<bool> _reassignWithRetry(
    Map<String, dynamic> appointment,
    Map<String, dynamic>? planned,
    List<Map<String, dynamic>> candidates,
  ) async {
    final tried = <String>{};
    Map<String, dynamic>? target =
        planned ?? await _findFreeBarber(appointment, candidates);

    for (var attempt = 0; attempt < 2 && target != null; attempt++) {
      tried.add(target['barber_id'] as String);
      if (await _reassignOne(appointment, target)) return true;
      target = await _findFreeBarber(appointment, candidates, exclude: tried);
    }
    return false;
  }

  Future<bool> _moveOne(Map<String, dynamic> appointment) async {
    final id = (appointment['id'] as num).toInt();
    final res = await supabase.rpc(
      'move_appointment_to_next_day',
      params: {'p_appointment_id': id},
    );
    if (res is! Map || res['success'] != true) {
      debugPrint('⚠️ Move failed: ${res is Map ? res['message'] : res}');
      return false;
    }

    final customerId = appointment['customer_id'];
    if (customerId != null) {
      try {
        final newDate = res['new_date']?.toString();
        int queueNumber = 1;
        try {
          final row = await supabase
              .from('appointments')
              .select('queue_number')
              .eq('id', id)
              .maybeSingle();
          queueNumber = (row?['queue_number'] as num?)?.toInt() ?? 1;
        } catch (_) {}

        await _notificationService.sendAppointmentMoved(
          customerId: customerId,
          newDate: _formatLeaveDate(newDate),
          queueNumber: queueNumber,
          appointmentId: id,
          bookingNumber: appointment['booking_number'] ?? '',
          oldDate: _formatLeaveDate(appointment['appointment_date']?.toString()),
        );
      } catch (e) {
        debugPrint('⚠️ Notification failed: $e');
      }
    }
    return true;
  }

  Future<bool> _cancelOne(
    Map<String, dynamic> appointment,
    String barberId,
    String reason,
  ) async {
    final id = (appointment['id'] as num).toInt();

    final updated = await supabase
        .from('appointments')
        .update({
          'status': 'cancelled',
          'cancel_reason': reason,
          'cancelled_by': supabase.auth.currentUser?.id,
        })
        .eq('id', id)
        .inFilter('status', ['pending', 'confirmed'])
        .select('id');

    if ((updated as List).isEmpty) return false;

    // renumber the queue of that day (best effort)
    try {
      await supabase.rpc(
        'assign_queue_numbers_with_shift',
        params: {
          'p_barber_id': barberId,
          'p_appointment_date': appointment['appointment_date'].toString(),
        },
      );
    } catch (e) {
      debugPrint('⚠️ Queue renumber failed: $e');
    }

    final customerId = appointment['customer_id'];
    if (customerId != null) {
      try {
        await _notificationService.sendAppointmentCancelled(
          customerId: customerId,
          reason: reason,
          appointmentId: id,
          bookingNumber: appointment['booking_number'] ?? '',
          cancelledBy: 'System',
        );
      } catch (e) {
        debugPrint('⚠️ Notification failed: $e');
      }
    }
    return true;
  }

  // ---------- one by one (customer choice dialog per booking) ----------

  Future<bool> _handleSingleWithDialog(
    Map<String, dynamic> appointment,
    Map<String, dynamic> leave,
    _LeaveImpact impact,
  ) async {
    final id = (appointment['id'] as num).toInt();
    final date = appointment['appointment_date']?.toString();
    final barberId = leave['barber_id'] as String;

    final customerName =
        impact.names[appointment['customer_id']?.toString()] ?? '';
    final serviceName = await _getServiceNameForAppointment(id);
    final freeBarber = await _findFreeBarber(appointment, impact.candidates);

    if (!mounted) return false;
    final choice = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => CustomerChoiceDialog(
        customerName: customerName.isEmpty ? 'Customer' : customerName,
        appointmentDate: _formatLeaveDate(date),
        appointmentTime:
            _formatApptTime(appointment['start_time']?.toString(), date),
        serviceName: serviceName,
        availableBarber: freeBarber,
        onAcceptNewBarber: () => Navigator.pop(dialogContext, 'accept'),
        onMoveToNextDay: () => Navigator.pop(dialogContext, 'next_day'),
        onCancel: () => Navigator.pop(dialogContext, 'cancel'),
      ),
    );

    if (!mounted || choice == null) return false;

    try {
      switch (choice) {
        case 'accept':
          if (freeBarber == null) return false;
          return await _reassignWithRetry(
            appointment,
            freeBarber,
            impact.candidates,
          );
        case 'next_day':
          return await _moveOne(appointment);
        case 'cancel':
          return await _cancelOne(
            appointment,
            barberId,
            'Customer cancelled due to barber leave',
          );
      }
    } catch (e) {
      debugPrint('❌ Error handling appointment $id: $e');
    }
    return false;
  }

  /// Applies the decision to every affected booking and reports the result.
  Future<void> _applyDecision(
    String decision,
    Map<String, dynamic> leave,
    _LeaveImpact impact,
  ) async {
    final barberId = leave['barber_id'] as String;
    int done = 0;
    int failed = 0;
    int notHandled = 0;

    if (decision == 'one_by_one') {
      for (final a in impact.affected) {
        final ok = await _handleSingleWithDialog(a, leave, impact);
        if (!mounted) return;
        ok ? done++ : notHandled++;
      }
    } else {
      _showLoader();
      try {
        for (final a in impact.affected) {
          final id = (a['id'] as num).toInt();
          try {
            bool ok = false;
            if (decision == 'reassign') {
              final planned = impact.plan[id];
              if (planned == null) {
                notHandled++;
                continue;
              }
              ok = await _reassignWithRetry(a, planned, impact.candidates);
            } else if (decision == 'next_day') {
              ok = await _moveOne(a);
            } else if (decision == 'cancel') {
              ok = await _cancelOne(
                a,
                barberId,
                'Cancelled due to barber leave',
              );
            }
            ok ? done++ : failed++;
          } catch (e) {
            debugPrint('❌ Error processing appointment $id: $e');
            failed++;
          }
        }
      } finally {
        _hideLoader();
      }
    }

    if (!mounted) return;
    final stillOpen = failed + notHandled;
    if (stillOpen == 0) {
      _showSnack('$done booking${done == 1 ? '' : 's'} processed');
    } else {
      _showSnack(
        '$done processed, $stillOpen still need action. Use "Affected bookings" on the leave to handle them.',
        color: _isDark ? Colors.orange[800] : Colors.orange,
        seconds: 5,
      );
    }
  }

  // ============================================
  // LEAVE APPROVAL (with the bookings decision)
  // ============================================

  Future<void> _approveLeaveWithReassign(Map<String, dynamic> leave) async {
    if (!mounted) return;
    final leaveId = (leave['id'] as num).toInt();

    // 1. which bookings does this leave touch? (works before approval)
    _showLoader();
    _LeaveImpact? impact;
    try {
      impact = await _prepareImpact(leave);
    } finally {
      _hideLoader();
    }
    if (!mounted) return;

    if (impact == null) {
      _showErrorSnack(
        'Could not check the affected bookings. The leave was not approved.',
      );
      await _loadData();
      return;
    }

    // 2. nothing affected: approve at once
    if (impact.affected.isEmpty) {
      if (await _setApproved(leaveId)) {
        _showSnack('Leave approved. No bookings affected.');
      }
      await _loadData();
      return;
    }

    // 3. ask what to do with the bookings BEFORE approving
    final decision = await _chooseDecision(leave, impact, allowLater: true);
    if (!mounted) return;
    if (decision == null) {
      await _loadData(); // back: the status dropdown shows the real status
      return;
    }
    if (decision == 'cancel' &&
        !await _confirmCancelAll(impact.affected.length)) {
      await _loadData();
      return;
    }

    // 4. approve, then apply
    if (!await _setApproved(leaveId)) {
      await _loadData();
      return;
    }

    if (decision == 'later') {
      _showSnack(
        'Leave approved. ${impact.affected.length} booking${impact.affected.length == 1 ? '' : 's'} still need action: use "Affected bookings".',
        color: _isDark ? Colors.orange[800] : Colors.orange,
        seconds: 5,
      );
    } else {
      await _applyDecision(decision, leave, impact);
    }

    await _loadData();
  }

  Future<bool> _setApproved(int leaveId) async {
    try {
      final currentUser = supabase.auth.currentUser;
      if (currentUser == null) throw Exception('No authenticated user');

      await supabase
          .from('barber_leaves')
          .update({'status': 'approved', 'approved_by': currentUser.id})
          .eq('id', leaveId);
      return true;
    } catch (e) {
      debugPrint('❌ Error approving leave: $e');
      _showErrorSnack('Error: $e');
      return false;
    }
  }

  /// "Affected bookings" button of an approved leave (also after an edit):
  /// the same decision, without approving.
  Future<void> _handleExistingLeaveBookings(Map<String, dynamic> leave) async {
    if (!mounted) return;

    _showLoader();
    _LeaveImpact? impact;
    try {
      impact = await _prepareImpact(leave);
    } finally {
      _hideLoader();
    }
    if (!mounted) return;

    if (impact == null) {
      _showErrorSnack('Could not check the affected bookings.');
      return;
    }
    if (impact.affected.isEmpty) {
      _showSnack('No bookings are affected by this leave.');
      return;
    }

    final decision = await _chooseDecision(leave, impact, allowLater: false);
    if (!mounted || decision == null) return;
    if (decision == 'cancel' &&
        !await _confirmCancelAll(impact.affected.length)) {
      return;
    }

    await _applyDecision(decision, leave, impact);
    await _loadData();
  }

  Future<void> _showRejectReasonDialog(
    int leaveId,
    Map<String, dynamic> leaveData,
  ) async {
    final TextEditingController reasonController = TextEditingController();

    try {
      final result = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          backgroundColor: _isDark ? const Color(0xFF1E1E1E) : Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(
            'Reject Leave',
            style: dialogContext.titleLarge.copyWith(
              color: _isDark ? Colors.white : Colors.black87,
            ),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Please provide a reason for rejecting this leave request:',
                  style: dialogContext.bodyMedium.copyWith(
                    color: _isDark ? Colors.white70 : Colors.black87,
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: reasonController,
                  maxLines: 3,
                  style: TextStyle(
                    color: _isDark ? Colors.white : Colors.black87,
                  ),
                  decoration: InputDecoration(
                    hintText: 'Enter reason...',
                    hintStyle: TextStyle(
                      color: _isDark ? Colors.white70 : Colors.grey[500],
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(
                        color: _isDark ? Colors.grey[700]! : Colors.grey[300]!,
                      ),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: const BorderSide(
                        color: AppTheme.primary,
                        width: 2,
                      ),
                    ),
                    fillColor: _isDark ? const Color(0xFF2A2A2A) : Colors.white,
                    filled: true,
                  ),
                  autofocus: true,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(
                'Cancel',
                style: TextStyle(
                  color: _isDark ? Colors.white60 : Colors.grey[600],
                ),
              ),
            ),
            ElevatedButton(
              onPressed: () {
                if (reasonController.text.trim().isEmpty) {
                  ScaffoldMessenger.of(dialogContext).showSnackBar(
                    const SnackBar(
                      content: Text('Please enter a reason'),
                      backgroundColor: Colors.red,
                    ),
                  );
                  return;
                }
                Navigator.pop(dialogContext, true);
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red,
                foregroundColor: Colors.white,
              ),
              child: const Text('Reject'),
            ),
          ],
        ),
      );

      if (result == true && mounted) {
        await _rejectLeaveWithReason(
          leaveId,
          reasonController.text.trim(),
          leaveData,
        );
      } else if (mounted) {
        await _loadData(); // the status dropdown shows the real status again
      }
    } finally {
      reasonController.dispose();
    }
  }

  Future<void> _rejectLeaveWithReason(
    int leaveId,
    String reason,
    Map<String, dynamic> leaveData,
  ) async {
    if (!mounted) return;
    setState(() => _isLoading = true);

    try {
      final currentUser = supabase.auth.currentUser;
      if (currentUser == null) throw Exception('No authenticated user');

      await supabase
          .from('barber_leaves')
          .update({
            'status': 'rejected',
            'rejection_reason': reason,
            // an absolute moment: always UTC
            'rejected_at': DateTime.now().toUtc().toIso8601String(),
            'rejected_by': currentUser.id,
          })
          .eq('id', leaveId);

      await _loadData();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Leave rejected: $reason'),
            backgroundColor: _isDark ? Colors.red[800] : Colors.red,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      debugPrint('❌ Error rejecting leave: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error: $e'),
            backgroundColor: _isDark ? Colors.red[800] : Colors.red,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // ============================================
  // HELPER METHODS
  // ============================================

  String _getLeaveTypeIcon(String type) {
    switch (type) {
      case 'full_day':
        return '📅';
      case 'half_day':
        return '⌛';
      case 'emergency':
        return '🚨';
      case 'short_leave':
        return '⏱️';
      default:
        return '📝';
    }
  }

  String _getLeaveTypeName(String type) {
    switch (type) {
      case 'full_day':
        return 'Full Day';
      case 'half_day':
        return 'Half Day';
      case 'emergency':
        return 'Emergency';
      case 'short_leave':
        return 'Short Leave';
      default:
        return type;
    }
  }

  Color _getStatusColor(String status) {
    switch (status) {
      case 'approved':
        return Colors.green;
      case 'rejected':
        return Colors.red;
      case 'pending':
        return Colors.orange;
      default:
        return Colors.grey;
    }
  }

  bool get _hasActiveFilters {
    return _selectedBarberId != null ||
        _selectedDate != null ||
        _selectedStatus != 'all' ||
        _selectedType != 'all';
  }

  // ============================================
  // FILTER WIDGETS
  // ============================================

  Widget _buildBarberFilter() {
    final isDark = _isDark;

    return SizedBox(
      height: 50,
      child: DropdownButtonFormField<String>(
        initialValue: _selectedBarberId,
        isExpanded: true,
        decoration: InputDecoration(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 8,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: BorderSide(
              color: isDark ? Colors.grey[700]! : Colors.grey[300]!,
            ),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: BorderSide(
              color: isDark ? Colors.grey[700]! : Colors.grey[300]!,
            ),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: const BorderSide(color: AppTheme.primary, width: 2),
          ),
          fillColor: isDark ? const Color(0xFF2A2A2A) : Colors.white,
          filled: true,
        ),
        hint: Text(
          'All Barbers',
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: isDark ? Colors.white60 : Colors.grey[600],
          ),
        ),
        dropdownColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        style: TextStyle(
          color: isDark ? Colors.white : Colors.black87,
        ),
        items: [
          DropdownMenuItem<String>(
            value: null,
            child: Text(
              'All Barbers',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: isDark ? Colors.white : Colors.black87,
              ),
            ),
          ),
          ..._barbers.map<DropdownMenuItem<String>>((b) {
            return DropdownMenuItem<String>(
              value: b['id'] as String,
              child: Text(
                b['name'] as String,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: isDark ? Colors.white : Colors.black87,
                ),
              ),
            );
          }),
        ],
        onChanged: (String? value) {
          setState(() {
            _selectedBarberId = value;
          });
        },
      ),
    );
  }

  Widget _buildDateFilter() {
    final isDark = _isDark;

    return GestureDetector(
      onTap: () async {
        // the SALON's today; the filter also reaches into the past
        // (old leaves can be looked up)
        final today = _salonToday;
        final first = DateTime(today.year - 2, today.month, today.day);
        final last = DateTime(today.year + 1, today.month, today.day);

        final date = await showDatePicker(
          context: context,
          initialDate: _selectedDate ?? today,
          firstDate: first,
          lastDate: last,
          builder: (dateCtx, child) {
            return MediaQuery(
              data: MediaQuery.of(dateCtx).copyWith(
                textScaler: const TextScaler.linear(1.0),
              ),
              child: Theme(
                data: Theme.of(dateCtx).copyWith(
                  colorScheme: ColorScheme(
                    brightness: isDark ? Brightness.dark : Brightness.light,
                    primary: AppTheme.primary,
                    onPrimary: Colors.white,
                    secondary: AppTheme.primary,
                    onSecondary: Colors.white,
                    error: Colors.red,
                    onError: Colors.white,
                    surface: isDark ? const Color(0xFF1E1E1E) : Colors.white,
                    onSurface: isDark ? Colors.white : Colors.black87,
                  ),
                  dialogTheme: DialogThemeData(
                    backgroundColor: isDark
                        ? const Color(0xFF1E1E1E)
                        : Colors.white,
                  ),
                ),
                child: _ShortViewportGuard(child: child!),
              ),
            );
          },
        );
        if (date != null && mounted) {
          setState(() => _selectedDate = _dateOnly(date));
        }
      },
      child: Container(
        height: 50,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          border: Border.all(
            color: isDark ? Colors.grey[700]! : Colors.grey[300]!,
          ),
          borderRadius: BorderRadius.circular(8),
          color: isDark ? const Color(0xFF2A2A2A) : Colors.white,
        ),
        child: Row(
          children: [
            Icon(
              Icons.calendar_today,
              size: 16,
              color: isDark ? Colors.white60 : Colors.grey[600],
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _selectedDate != null
                    ? _formatDateForPicker(_selectedDate!)
                    : 'Select Date',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: _selectedDate != null
                      ? (isDark ? Colors.white : Colors.black)
                      : (isDark ? Colors.white70 : Colors.grey[500]),
                ),
              ),
            ),
            if (_selectedDate != null)
              IconButton(
                icon: Icon(
                  Icons.close,
                  size: 16,
                  color: isDark ? Colors.white60 : Colors.grey[500],
                ),
                onPressed: () {
                  if (mounted) {
                    setState(() => _selectedDate = null);
                  }
                },
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildTypeFilter() {
    final isDark = _isDark;

    return SizedBox(
      height: 50,
      child: DropdownButtonFormField<String>(
        initialValue: _selectedType,
        isExpanded: true,
        decoration: InputDecoration(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 8,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: BorderSide(
              color: isDark ? Colors.grey[700]! : Colors.grey[300]!,
            ),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: BorderSide(
              color: isDark ? Colors.grey[700]! : Colors.grey[300]!,
            ),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: const BorderSide(color: AppTheme.primary, width: 2),
          ),
          fillColor: isDark ? const Color(0xFF2A2A2A) : Colors.white,
          filled: true,
        ),
        dropdownColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        style: TextStyle(
          color: isDark ? Colors.white : Colors.black87,
        ),
        items: const [
          DropdownMenuItem<String>(
              value: 'all',
              child: Text('All Types', overflow: TextOverflow.ellipsis)),
          DropdownMenuItem<String>(
              value: 'full_day',
              child: Text('Full Day', overflow: TextOverflow.ellipsis)),
          DropdownMenuItem<String>(
              value: 'half_day',
              child: Text('Half Day', overflow: TextOverflow.ellipsis)),
          DropdownMenuItem<String>(
            value: 'emergency',
            child: Text('Emergency', overflow: TextOverflow.ellipsis),
          ),
          DropdownMenuItem<String>(
            value: 'short_leave',
            child: Text('Short Leave', overflow: TextOverflow.ellipsis),
          ),
        ],
        onChanged: (String? value) {
          if (mounted) {
            setState(() {
              _selectedType = value ?? 'all';
            });
          }
        },
      ),
    );
  }

  Widget _buildStatusFilter() {
    final isDark = _isDark;

    return SizedBox(
      height: 50,
      child: DropdownButtonFormField<String>(
        initialValue: _selectedStatus,
        isExpanded: true,
        decoration: InputDecoration(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 8,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: BorderSide(
              color: isDark ? Colors.grey[700]! : Colors.grey[300]!,
            ),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: BorderSide(
              color: isDark ? Colors.grey[700]! : Colors.grey[300]!,
            ),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: const BorderSide(color: AppTheme.primary, width: 2),
          ),
          fillColor: isDark ? const Color(0xFF2A2A2A) : Colors.white,
          filled: true,
        ),
        dropdownColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        style: TextStyle(
          color: isDark ? Colors.white : Colors.black87,
        ),
        items: const [
          DropdownMenuItem<String>(
              value: 'all',
              child: Text('All Status', overflow: TextOverflow.ellipsis)),
          DropdownMenuItem<String>(
              value: 'pending',
              child: Text('Pending', overflow: TextOverflow.ellipsis)),
          DropdownMenuItem<String>(
              value: 'approved',
              child: Text('Approved', overflow: TextOverflow.ellipsis)),
          DropdownMenuItem<String>(
              value: 'rejected',
              child: Text('Rejected', overflow: TextOverflow.ellipsis)),
        ],
        onChanged: (String? value) {
          if (mounted) {
            setState(() {
              _selectedStatus = value ?? 'all';
            });
          }
        },
      ),
    );
  }

  Widget _buildStatusCell(Map<String, dynamic> leave, String status) {
    final Color statusColor = _getStatusColor(status);
    final isDark = _isDark;

    const validStatuses = ['pending', 'approved', 'rejected'];
    final safeStatus = validStatuses.contains(status) ? status : 'pending';

    return Container(
      constraints: const BoxConstraints(maxWidth: 130),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: statusColor.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: safeStatus,
          isDense: true,
          icon: Icon(Icons.arrow_drop_down, color: statusColor, size: 16),
          iconSize: 16,
          elevation: 8,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.bold,
            color: statusColor,
          ),
          underline: const SizedBox.shrink(),
          dropdownColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
          onChanged: (String? newValue) {
            if (newValue != null && newValue != leave['status']) {
              if (newValue == 'rejected') {
                _showRejectReasonDialog(leave['id'], leave);
              } else if (newValue == 'approved') {
                _approveLeaveWithReassign(leave);
              } else {
                _updateLeaveStatus(leave['id'], newValue);
              }
            }
          },
          items: [
            DropdownMenuItem(
              value: 'pending',
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const _StatusDot(color: Colors.orange),
                  const SizedBox(width: 4),
                  Text(
                    'Pending',
                    style: TextStyle(
                      fontSize: 11,
                      color: isDark ? Colors.white : Colors.black87,
                    ),
                  ),
                ],
              ),
            ),
            DropdownMenuItem(
              value: 'approved',
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const _StatusDot(color: Colors.green),
                  const SizedBox(width: 4),
                  Text(
                    'Approved',
                    style: TextStyle(
                      fontSize: 11,
                      color: isDark ? Colors.white : Colors.black87,
                    ),
                  ),
                ],
              ),
            ),
            DropdownMenuItem(
              value: 'rejected',
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const _StatusDot(color: Colors.red),
                  const SizedBox(width: 4),
                  Text(
                    'Rejected',
                    style: TextStyle(
                      fontSize: 11,
                      color: isDark ? Colors.white : Colors.black87,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _updateLeaveStatus(int leaveId, String status) async {
    if (status == 'rejected' || status == 'approved') return;
    if (!mounted) return;

    final bool? confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          backgroundColor: _isDark ? const Color(0xFF1E1E1E) : Colors.white,
          title: Text(
            'Update Status',
            style: dialogContext.titleLarge.copyWith(
              color: _isDark ? Colors.white : Colors.black87,
            ),
          ),
          content: Text(
            'Are you sure you want to change status to ${status.toUpperCase()}?',
            style: dialogContext.bodyMedium.copyWith(
              color: _isDark ? Colors.white70 : Colors.black87,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(
                'Cancel',
                style: TextStyle(
                  color: _isDark ? Colors.white60 : Colors.grey[600],
                ),
              ),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.orange,
                foregroundColor: Colors.white,
              ),
              child: const Text('Update'),
            ),
          ],
        );
      },
    );

    if (confirm == true && mounted) {
      setState(() => _isLoading = true);

      try {
        await supabase
            .from('barber_leaves')
            .update({'status': status})
            .eq('id', leaveId);

        await _loadData();

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Status updated to ${status.toUpperCase()}'),
              backgroundColor: _isDark ? Colors.orange[800] : Colors.orange,
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          setState(() => _isLoading = false);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Error updating leave: $e'),
              backgroundColor: _isDark ? Colors.red[800] : Colors.red,
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      }
    } else if (mounted) {
      await _loadData(); // the dropdown shows the real status again
    }
  }

  Future<void> _addLeave() async {
    if (widget.salonId == null || !_salonLoaded) {
      _showErrorSnack('The salon settings are not loaded yet. Please retry.');
      return;
    }

    if (_barbers.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No barbers to add leave'),
          backgroundColor: Colors.orange,
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialogContext) => _AddEditLeaveDialog(
        barbers: _barbers,
        salonId: widget.salonId!,
        salonTimezone: _salonTimezone,
        userTimezone: _userTimezone,
        salonOpenTimeUtc: _salonOpenTimeUtc,
        salonCloseTimeUtc: _salonCloseTimeUtc,
        holidayByDate: _holidayByDate,
      ),
    );

    if (result != null && result['success'] == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Leave request added'),
          backgroundColor: Colors.green,
          behavior: SnackBarBehavior.floating,
        ),
      );
      await _loadData();
    }
  }

  Future<void> _editLeave(Map<String, dynamic> leave) async {
    if (widget.salonId == null || !_salonLoaded) {
      _showErrorSnack('The salon settings are not loaded yet. Please retry.');
      return;
    }

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialogContext) => _AddEditLeaveDialog(
        barbers: _barbers,
        salonId: widget.salonId!,
        salonTimezone: _salonTimezone,
        userTimezone: _userTimezone,
        salonOpenTimeUtc: _salonOpenTimeUtc,
        salonCloseTimeUtc: _salonCloseTimeUtc,
        leaveToEdit: leave,
        holidayByDate: _holidayByDate,
      ),
    );

    if (result != null && result['success'] == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Leave updated successfully'),
          backgroundColor: Colors.green,
          behavior: SnackBarBehavior.floating,
        ),
      );
      await _loadData();

      // an APPROVED leave that now covers other bookings: decide about them
      if (result['needs_handling'] == true && mounted) {
        final updated = _leaves.firstWhere(
          (l) => l['id'] == leave['id'],
          orElse: () => <String, dynamic>{},
        );
        if (updated.isNotEmpty && updated['status'] == 'approved') {
          await _handleExistingLeaveBookings(updated);
        }
      }
    }
  }

  Future<void> _deleteLeave(Map<String, dynamic> leave) async {
    if (!mounted) return;

    final bool? confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          backgroundColor: _isDark ? const Color(0xFF1E1E1E) : Colors.white,
          title: Text(
            'Delete Leave',
            style: dialogContext.titleLarge.copyWith(
              color: _isDark ? Colors.white : Colors.black87,
            ),
          ),
          content: Text(
            'Are you sure you want to delete this leave request? This action cannot be undone.',
            style: dialogContext.bodyMedium.copyWith(
              color: _isDark ? Colors.white70 : Colors.black87,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(
                'Cancel',
                style: TextStyle(
                  color: _isDark ? Colors.white60 : Colors.grey[600],
                ),
              ),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red,
                foregroundColor: Colors.white,
              ),
              child: const Text('Delete'),
            ),
          ],
        );
      },
    );

    if (confirm == true && mounted) {
      setState(() => _isLoading = true);

      try {
        await supabase.from('barber_leaves').delete().eq('id', leave['id']);

        await _loadData();

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Leave deleted successfully'),
              backgroundColor: Colors.green,
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          setState(() => _isLoading = false);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Error deleting leave: $e'),
              backgroundColor: _isDark ? Colors.red[800] : Colors.red,
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      }
    }
  }

  // ============================================
  // MAIN BUILD
  // ============================================

  @override
  Widget build(BuildContext context) {
    final double padding = _isWeb ? 24.0 : 16.0;

    return Scaffold(
      backgroundColor: _isDark ? const Color(0xFF121212) : Colors.white,
      appBar: AppBar(
        titleSpacing: 0,
        title: const Text(
          'Barber Leaves',
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.bold,
          ),
        ),
        backgroundColor: AppTheme.primary,
        foregroundColor: Colors.white,
        centerTitle: _isWeb,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.white),
          onPressed: () => Navigator.pop(context),
          tooltip: 'Back',
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.calendar_today, color: Colors.white),
            onPressed: () {
              context.push('/owner/salon/holidays?salonId=${widget.salonId}');
            },
            tooltip: 'Manage Holidays',
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: _addLeave,
        backgroundColor: AppTheme.primary,
        foregroundColor: Colors.white,
        child: const Icon(Icons.add),
      ),
      body: SafeArea(
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: _buildFiltersSection(_isWeb, padding),
            ),
            SliverFillRemaining(
              hasScrollBody: true,
              child: _buildMainContent(_isWeb, padding),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFiltersSection(bool isWeb, double padding) {
    final isDark = _isDark;

    return Container(
      padding: EdgeInsets.all(padding),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        border: Border(
          bottom: BorderSide(
            color: isDark ? Colors.grey[800]! : Colors.grey[300]!,
          ),
        ),
      ),
      child: isWeb
          ? Row(
              children: [
                Expanded(child: _buildBarberFilter()),
                const SizedBox(width: 12),
                Expanded(child: _buildDateFilter()),
                const SizedBox(width: 12),
                Expanded(child: _buildTypeFilter()),
                const SizedBox(width: 12),
                Expanded(child: _buildStatusFilter()),
                const SizedBox(width: 12),
                if (_hasActiveFilters) ...[
                  OutlinedButton.icon(
                    onPressed: _clearFilters,
                    icon: const Icon(Icons.clear, size: 18),
                    label: const Text('Clear'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor:
                          isDark ? Colors.white70 : Colors.grey[700],
                      side: BorderSide(
                        color: isDark ? Colors.grey[700]! : Colors.grey[400]!,
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 16,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                ],
                ElevatedButton.icon(
                  onPressed: _applyFilters,
                  icon: const Icon(Icons.filter_alt),
                  label: const Text('Apply Filters'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.primary,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 16,
                    ),
                  ),
                ),
              ],
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildBarberFilter(),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(child: _buildDateFilter()),
                    const SizedBox(width: 8),
                    Expanded(child: _buildTypeFilter()),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(child: _buildStatusFilter()),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: _applyFilters,
                        icon: const Icon(Icons.filter_alt),
                        label: const Text(
                          'Apply',
                          overflow: TextOverflow.ellipsis,
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppTheme.primary,
                          foregroundColor: Colors.white,
                        ),
                      ),
                    ),
                    if (_hasActiveFilters) ...[
                      const SizedBox(width: 8),
                      IconButton(
                        onPressed: _clearFilters,
                        icon: const Icon(Icons.clear),
                        tooltip: 'Clear Filters',
                        style: IconButton.styleFrom(
                          backgroundColor: isDark
                              ? Colors.grey[800]
                              : Colors.grey[200],
                          foregroundColor:
                              isDark ? Colors.white70 : Colors.grey[700],
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
    );
  }

  Widget _scrollableCentered(Widget child) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: constraints.maxHeight > 0 ? constraints.maxHeight : 0,
            ),
            child: Center(child: child),
          ),
        );
      },
    );
  }

  Widget _buildMainContent(bool isWeb, double padding) {
    final isDark = _isDark;

    if (_isLoading) {
      return _scrollableCentered(
        Padding(
          padding: EdgeInsets.all(padding),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(color: AppTheme.primary),
              const SizedBox(height: 16),
              Text(
                'Loading...',
                style: TextStyle(
                  color: isDark ? Colors.white60 : Colors.grey,
                ),
              ),
            ],
          ),
        ),
      );
    }

    // the salon settings could not be loaded: nothing is shown or saved
    // with a guessed timezone
    if (_loadError != null) {
      return _scrollableCentered(
        Padding(
          padding: EdgeInsets.all(padding),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.cloud_off,
                size: 64,
                color: isDark ? Colors.white30 : Colors.grey[400],
              ),
              const SizedBox(height: 16),
              Text(
                _loadError!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 15,
                  color: isDark ? Colors.white60 : Colors.grey[700],
                ),
              ),
              const SizedBox(height: 20),
              ElevatedButton.icon(
                onPressed: _loadData,
                icon: const Icon(Icons.refresh),
                label: const Text('Retry'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primary,
                  foregroundColor: Colors.white,
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (_barbers.isEmpty) {
      return _scrollableCentered(
        Padding(
          padding: EdgeInsets.all(padding),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.person_off,
                size: isWeb ? 80 : 64,
                color: isDark ? Colors.white30 : Colors.grey[400],
              ),
              const SizedBox(height: 16),
              Text(
                'No barbers found',
                style: TextStyle(
                  fontSize: isWeb ? 18 : 16,
                  color: isDark ? Colors.white60 : Colors.grey,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Add barbers first to manage leaves',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: isDark ? Colors.white70 : Colors.grey[600],
                ),
              ),
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: () => context.pop(),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primary,
                  foregroundColor: Colors.white,
                ),
                child: const Text('Go Back'),
              ),
            ],
          ),
        ),
      );
    }

    if (_leaves.isEmpty) {
      return _scrollableCentered(
        Padding(
          padding: EdgeInsets.all(padding),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.beach_access,
                size: isWeb ? 80 : 64,
                color: isDark ? Colors.white30 : Colors.grey[400],
              ),
              const SizedBox(height: 16),
              Text(
                'No leave records',
                style: TextStyle(
                  fontSize: isWeb ? 18 : 16,
                  color: isDark ? Colors.white60 : Colors.grey,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _hasActiveFilters
                    ? 'Try clearing filters or add a new leave'
                    : 'Use + button to add leave for barbers',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: isDark ? Colors.white70 : Colors.grey[600],
                ),
              ),
              if (_hasActiveFilters) ...[
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  onPressed: _clearFilters,
                  icon: const Icon(Icons.clear, size: 18),
                  label: const Text('Clear Filters'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.primary,
                    side: BorderSide(color: AppTheme.primary),
                  ),
                ),
              ],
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
            child: SingleChildScrollView(
              controller: _scrollController,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.all(padding),
              child: _buildWebContent(),
            ),
          )
        : _buildMobileContent();
  }

  Widget _buildWebContent() {
    return Column(
      children: [
        _buildStatsCard(),
        const SizedBox(height: 16),
        _buildWebTableHeader(),
        const SizedBox(height: 8),
        ..._leaves.map((leave) => _buildWebLeaveRow(leave)),
        const SizedBox(height: 20),
      ],
    );
  }

  Widget _buildMobileContent() {
    return RefreshIndicator(
      onRefresh: _loadData,
      color: AppTheme.primary,
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        itemCount: _leaves.length,
        itemBuilder: (context, index) {
          final leave = _leaves[index];
          return _buildMobileLeaveCard(leave);
        },
      ),
    );
  }

  Widget _buildStatsCard() {
    final isDark = _isDark;

    return Card(
      color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              _buildStatItem(
                'Total',
                _leaves.length.toString(),
                Icons.event_note,
              ),
              VerticalDivider(
                width: 1,
                thickness: 1,
                color: isDark ? Colors.grey[800]! : Colors.grey[300],
              ),
              _buildStatItem(
                'Pending',
                _leaves.where((l) => l['status'] == 'pending').length.toString(),
                Icons.pending,
                Colors.orange,
              ),
              VerticalDivider(
                width: 1,
                thickness: 1,
                color: isDark ? Colors.grey[800]! : Colors.grey[300],
              ),
              _buildStatItem(
                'Approved',
                _leaves
                    .where((l) => l['status'] == 'approved')
                    .length
                    .toString(),
                Icons.check_circle,
                Colors.green,
              ),
              VerticalDivider(
                width: 1,
                thickness: 1,
                color: isDark ? Colors.grey[800]! : Colors.grey[300],
              ),
              _buildStatItem(
                'Rejected',
                _leaves
                    .where((l) => l['status'] == 'rejected')
                    .length
                    .toString(),
                Icons.cancel,
                Colors.red,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStatItem(
    String label,
    String value,
    IconData icon, [
    Color? color,
  ]) {
    final isDark = _isDark;
    final accentColor = color ?? AppTheme.primary;

    return Expanded(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 20, color: accentColor),
          const SizedBox(width: 8),
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  value,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: isDark ? Colors.white : Colors.black87,
                  ),
                ),
                Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: isDark ? Colors.white60 : Colors.grey[600],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWebTableHeader() {
    final isDark = _isDark;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.primary.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Expanded(
            flex: 2,
            child: Text(
              'Barber',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: isDark ? Colors.white : Colors.black87,
              ),
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              'Date',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: isDark ? Colors.white : Colors.black87,
              ),
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              'Type',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: isDark ? Colors.white : Colors.black87,
              ),
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              'Time',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: isDark ? Colors.white : Colors.black87,
              ),
            ),
          ),
          Expanded(
            flex: 3,
            child: Text(
              'Reason',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: isDark ? Colors.white : Colors.black87,
              ),
            ),
          ),
          Expanded(
            flex: 1,
            child: Text(
              'Status',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: isDark ? Colors.white : Colors.black87,
              ),
              textAlign: TextAlign.center,
            ),
          ),
          Expanded(
            flex: 3,
            child: Text(
              'Actions',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: isDark ? Colors.white : Colors.black87,
              ),
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
    );
  }

  /// "Affected bookings" button (approved leave, today or later)
  Widget _affectedBookingsButton(Map<String, dynamic> leave) {
    if (leave['status'] != 'approved' || !_isUpcoming(leave)) {
      return const SizedBox.shrink();
    }
    return IconButton(
      icon: Icon(
        Icons.event_busy,
        color: _isDark ? Colors.orange[300] : Colors.orange[800],
      ),
      onPressed: () => _handleExistingLeaveBookings(leave),
      tooltip: 'Affected bookings',
    );
  }

  Widget _buildWebLeaveRow(Map<String, dynamic> leave) {
    final isDark = _isDark;
    final barberId = leave['barber_id'] as String;
    final profile = _barberProfiles[barberId] ?? {};
    final barberName = profile['full_name'] ?? 'Unknown';
    final avatarUrl = profile['avatar_url'];
    final hasAvatar = avatarUrl != null && avatarUrl.toString().isNotEmpty;
    final leaveDate = _formatLeaveDate(leave['leave_date']);
    final leaveType = leave['leave_type'] ?? 'full_day';
    final status = leave['status'] ?? 'pending';
    final reason = leave['reason'] ?? 'No reason provided';
    final rejectionReason = leave['rejection_reason'];
    final isHoliday = _isHoliday(leave['leave_date']);
    final holidayName = _getHolidayName(leave['leave_date']);

    String timeDisplay = '';
    String? userTimeDisplay;
    if (leaveType == 'full_day' || leaveType == 'emergency') {
      timeDisplay = 'All Day';
    } else if (leaveType == 'half_day' || leaveType == 'short_leave') {
      final startSalon = _formatUtcToSalonTime(leave['start_time']);
      final endSalon = _formatUtcToSalonTime(leave['end_time']);
      timeDisplay = '$startSalon - $endSalon';

      final userStart = _formatUtcToUserTime(leave['start_time']);
      final userEnd = _formatUtcToUserTime(leave['end_time']);
      if (userStart.isNotEmpty && userEnd.isNotEmpty) {
        userTimeDisplay = '$userStart - $userEnd';
      }
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isHoliday
            ? Colors.orange.withValues(alpha: 0.05)
            : (isDark ? const Color(0xFF1E1E1E) : Colors.white),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: isHoliday
              ? Colors.orange
              : (isDark ? Colors.grey[700]! : Colors.grey[200]!),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            flex: 2,
            child: Row(
              children: [
                CircleAvatar(
                  radius: 16,
                  backgroundColor: AppTheme.primary.withValues(alpha: 0.1),
                  backgroundImage: hasAvatar
                      ? NetworkImage(avatarUrl.toString())
                      : null,
                  child: !hasAvatar
                      ? Text(
                          _safeInitial(barberName),
                          style: TextStyle(
                            color: AppTheme.primary,
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        )
                      : null,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    barberName,
                    style: TextStyle(
                      fontWeight: FontWeight.w500,
                      color: isDark ? Colors.white : Colors.black87,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            flex: 2,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  leaveDate,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isDark ? Colors.white : Colors.black87,
                  ),
                ),
                if (isHoliday && holidayName != null)
                  Text(
                    '⚠️ $holidayName',
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 10,
                      color: Colors.orange,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            flex: 2,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _getLeaveTypeIcon(leaveType),
                  style: const TextStyle(fontSize: 14),
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    _getLeaveTypeName(leaveType),
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: isDark ? Colors.white : Colors.black87,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            flex: 2,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  timeDisplay,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: isDark ? Colors.white70 : Colors.black87,
                  ),
                ),
                if (userTimeDisplay != null)
                  Text(
                    'Your time: $userTimeDisplay',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10,
                      fontStyle: FontStyle.italic,
                      color: isDark ? Colors.blue[300] : Colors.blue[700],
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  reason,
                  style: TextStyle(
                    fontSize: 12,
                    color: isDark ? Colors.white70 : Colors.grey[700],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (status == 'rejected' && rejectionReason != null) ...[
                  const SizedBox(height: 2),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.red.withValues(alpha: 0.05),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      'Rejected: $rejectionReason',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 10,
                        color: Colors.red,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          Expanded(
            flex: 1,
            child: Center(child: _buildStatusCell(leave, status)),
          ),
          Expanded(
            flex: 3,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                _affectedBookingsButton(leave),
                IconButton(
                  icon: Icon(
                    Icons.edit,
                    color: isDark ? Colors.blue[300] : Colors.blue,
                  ),
                  onPressed: () => _editLeave(leave),
                  tooltip: 'Edit',
                ),
                IconButton(
                  icon: Icon(
                    Icons.delete,
                    color: isDark ? Colors.red[300] : Colors.red,
                  ),
                  onPressed: () => _deleteLeave(leave),
                  tooltip: 'Delete',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileLeaveCard(Map<String, dynamic> leave) {
    final isDark = _isDark;
    final barberId = leave['barber_id'] as String;
    final profile = _barberProfiles[barberId] ?? {};
    final barberName = profile['full_name'] ?? 'Unknown';
    final avatarUrl = profile['avatar_url'];
    final hasAvatar = avatarUrl != null && avatarUrl.toString().isNotEmpty;
    final leaveDate = _formatLeaveDate(leave['leave_date']);
    final leaveType = leave['leave_type'] ?? 'full_day';
    final status = leave['status'] ?? 'pending';
    final reason = leave['reason'] ?? 'No reason provided';
    final rejectionReason = leave['rejection_reason'];
    final isHoliday = _isHoliday(leave['leave_date']);
    final holidayName = _getHolidayName(leave['leave_date']);

    String timeDisplay = '';
    String? userTimeDisplay;
    if (leaveType == 'full_day' || leaveType == 'emergency') {
      timeDisplay = 'All Day';
    } else if (leaveType == 'half_day' || leaveType == 'short_leave') {
      final startSalon = _formatUtcToSalonTime(leave['start_time']);
      final endSalon = _formatUtcToSalonTime(leave['end_time']);
      timeDisplay = '$startSalon - $endSalon';

      final userStart = _formatUtcToUserTime(leave['start_time']);
      final userEnd = _formatUtcToUserTime(leave['end_time']);
      if (userStart.isNotEmpty && userEnd.isNotEmpty) {
        userTimeDisplay = '$userStart - $userEnd';
      }
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CircleAvatar(
                  radius: 24,
                  backgroundColor: AppTheme.primary.withValues(alpha: 0.1),
                  backgroundImage: hasAvatar
                      ? NetworkImage(avatarUrl.toString())
                      : null,
                  child: !hasAvatar
                      ? Text(
                          _safeInitial(barberName),
                          style: TextStyle(
                            color: AppTheme.primary,
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                          ),
                        )
                      : null,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              barberName,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 16,
                                color: isDark ? Colors.white : Colors.black87,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          _buildStatusCell(leave, status),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.calendar_today,
                            size: 14,
                            color: isDark ? Colors.white60 : Colors.grey[600],
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              leaveDate,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                color:
                                    isDark ? Colors.white70 : Colors.grey[800],
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (isHoliday && holidayName != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          '⚠️ $holidayName',
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11,
                            color: Colors.orange,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Text(
                            _getLeaveTypeIcon(leaveType),
                            style: const TextStyle(fontSize: 14),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            _getLeaveTypeName(leaveType),
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              color:
                                  isDark ? Colors.white70 : Colors.grey[800],
                            ),
                          ),
                          const SizedBox(width: 8),
                          if (timeDisplay.isNotEmpty)
                            Expanded(
                              child: Text(
                                '• $timeDisplay',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: isDark
                                      ? Colors.white60
                                      : Colors.grey[600],
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                      ),
                      if (userTimeDisplay != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            'Your time: $userTimeDisplay',
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              fontStyle: FontStyle.italic,
                              color:
                                  isDark ? Colors.blue[300] : Colors.blue[700],
                            ),
                          ),
                        ),
                      const SizedBox(height: 4),
                      Text(
                        reason,
                        style: TextStyle(
                          fontSize: 12,
                          color: isDark ? Colors.white70 : Colors.grey[700],
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (status == 'rejected' && rejectionReason != null) ...[
                        const SizedBox(height: 4),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.red.withValues(alpha: 0.05),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            'Rejected: $rejectionReason',
                            overflow: TextOverflow.ellipsis,
                            maxLines: 2,
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.red,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF2A2A2A) : Colors.grey[50],
              borderRadius: const BorderRadius.only(
                bottomLeft: Radius.circular(12),
                bottomRight: Radius.circular(12),
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              mainAxisSize: MainAxisSize.min,
              children: [
                _affectedBookingsButton(leave),
                IconButton(
                  icon: Icon(
                    Icons.edit,
                    color: isDark ? Colors.blue[300] : Colors.blue,
                  ),
                  onPressed: () => _editLeave(leave),
                  tooltip: 'Edit',
                ),
                IconButton(
                  icon: Icon(
                    Icons.delete,
                    color: isDark ? Colors.red[300] : Colors.red,
                  ),
                  onPressed: () => _deleteLeave(leave),
                  tooltip: 'Delete',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// Small helper widget used inside status dropdown items above.
class _StatusDot extends StatelessWidget {
  final Color color;
  const _StatusDot({required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}

// ==================== LEAVE IMPACT (DECISION) DIALOG ====================

/// What to do with the bookings of a leave.
/// Returns 'reassign' | 'next_day' | 'one_by_one' | 'cancel' | 'later' | null
class _LeaveImpactDialog extends StatelessWidget {
  final bool isDark;
  final String leaveText;
  final String barberName;
  final List<_AffectedRow> rows;
  final int reassignCount;
  final bool allowLater;

  const _LeaveImpactDialog({
    required this.isDark,
    required this.leaveText,
    required this.barberName,
    required this.rows,
    required this.reassignCount,
    required this.allowLater,
  });

  static const int _maxShown = 30;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final n = rows.length;
    final shown = rows.take(_maxShown).toList();
    final extra = n - shown.length;

    final textColor = isDark ? Colors.white : Colors.black87;
    final subColor = isDark ? Colors.white60 : Colors.grey[600]!;

    Widget action(
      String label,
      String code,
      IconData icon, {
      Color? color,
      bool filled = false,
    }) {
      final c = color ?? AppTheme.primary;
      final child = Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 18),
          const SizedBox(width: 8),
          Flexible(child: Text(label, textAlign: TextAlign.center)),
        ],
      );
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: SizedBox(
          width: double.infinity,
          child: filled
              ? ElevatedButton(
                  onPressed: () => Navigator.pop(context, code),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: c,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  child: child,
                )
              : OutlinedButton(
                  onPressed: () => Navigator.pop(context, code),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: c,
                    side: BorderSide(color: c.withValues(alpha: 0.6)),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  child: child,
                ),
        ),
      );
    }

    return Dialog(
      backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 24),
      child: Container(
        width: context.isWeb ? 520 : size.width * 0.94,
        constraints: BoxConstraints(maxHeight: size.height * 0.9),
        padding: EdgeInsets.all(context.isWeb ? 24 : 16),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.orange.withValues(alpha: 0.15),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.event_busy,
                      color: Colors.orange,
                      size: 24,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      '$n booking${n == 1 ? '' : 's'} affected',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: textColor,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                '$barberName · $leaveText (salon time)',
                style: TextStyle(fontSize: 12, color: subColor),
              ),
              const SizedBox(height: 12),
              Container(
                constraints: const BoxConstraints(maxHeight: 220),
                decoration: BoxDecoration(
                  border: Border.all(
                    color: isDark ? Colors.grey[700]! : Colors.grey[300]!,
                  ),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.all(10),
                  children: [
                    for (final r in shown)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              r.isVip ? Icons.star : Icons.event,
                              size: 16,
                              color: r.isVip ? Colors.amber[700] : subColor,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${r.time}${r.isVip ? '  ⭐ VIP' : ''}',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: textColor,
                                    ),
                                  ),
                                  if (r.title.isNotEmpty)
                                    Text(
                                      r.title,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: subColor,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            Icon(
                              r.canReassign
                                  ? Icons.check_circle
                                  : Icons.remove_circle_outline,
                              size: 16,
                              color: r.canReassign
                                  ? Colors.green
                                  : Colors.grey,
                            ),
                          ],
                        ),
                      ),
                    if (extra > 0)
                      Text(
                        '+ $extra more',
                        style: TextStyle(fontSize: 12, color: subColor),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '✔ another barber is free · ⊖ nobody is free at that time',
                style: TextStyle(fontSize: 10, color: subColor),
              ),
              const SizedBox(height: 14),
              Text(
                'What should happen to these bookings?',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: textColor,
                ),
              ),
              const SizedBox(height: 10),
              if (reassignCount > 0)
                action(
                  reassignCount == n
                      ? 'Reassign to other barbers'
                      : 'Reassign to other barbers ($reassignCount of $n)',
                  'reassign',
                  Icons.swap_horiz,
                  filled: true,
                ),
              action(
                'Move to the next free day (same barber)',
                'next_day',
                Icons.event_available,
              ),
              if (n > 1)
                action(
                  'Review one by one',
                  'one_by_one',
                  Icons.list_alt,
                ),
              action(
                'Cancel the bookings',
                'cancel',
                Icons.cancel_outlined,
                color: Colors.red,
              ),
              if (allowLater)
                action(
                  'Approve now, handle the bookings later',
                  'later',
                  Icons.schedule,
                  color: Colors.orange[800],
                ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(
                    allowLater ? 'Back (do not approve)' : 'Close',
                    style: TextStyle(color: subColor),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ==================== ADD/EDIT LEAVE DIALOG ====================

class _AddEditLeaveDialog extends StatefulWidget {
  static const String kDefaultSalonTimezone = 'Asia/Colombo';

  final List<Map<String, dynamic>> barbers;
  final String salonId;
  final String salonTimezone;
  final String userTimezone;
  final String? salonOpenTimeUtc;
  final String? salonCloseTimeUtc;
  final Map<String, dynamic>? leaveToEdit;
  // 'yyyy-MM-dd' -> holiday name
  final Map<String, String> holidayByDate;

  const _AddEditLeaveDialog({
    required this.barbers,
    required this.salonId,
    required this.salonTimezone,
    required this.userTimezone,
    this.salonOpenTimeUtc,
    this.salonCloseTimeUtc,
    this.leaveToEdit,
    required this.holidayByDate,
  });

  @override
  State<_AddEditLeaveDialog> createState() => _AddEditLeaveDialogState();
}

class _AddEditLeaveDialogState extends State<_AddEditLeaveDialog> {
  final supabase = Supabase.instance.client;

  String? _selectedBarberId;
  DateTime? _selectedLocalDate; // plain salon-local date
  String _leaveType = 'full_day';
  final TextEditingController _reasonController = TextEditingController();

  TimeOfDay _startLocalTime = const TimeOfDay(hour: 9, minute: 0);
  TimeOfDay _endLocalTime = const TimeOfDay(hour: 17, minute: 0);

  bool _isLoading = false;
  String? _errorMessage;
  bool _isEditMode = false;
  int _editLeaveId = 0;

  TimeOfDay? _minLocalTime;
  TimeOfDay? _maxLocalTime;

  bool _isHoliday = false;
  String? _holidayName;

  bool _isWeb = false;
  bool _isDark = false;

  bool get _isSameTimezone {
    return widget.salonTimezone.isEmpty || widget.userTimezone.isEmpty
        ? true
        : widget.salonTimezone == widget.userTimezone;
  }

  String get _effectiveSalonTimezone {
    return widget.salonTimezone.isNotEmpty
        ? widget.salonTimezone
        : _AddEditLeaveDialog.kDefaultSalonTimezone;
  }

  /// The salon's today (plain date)
  DateTime get _salonToday {
    try {
      final n = TimezoneService.getNowInTimezone(_effectiveSalonTimezone);
      return DateTime(n.year, n.month, n.day);
    } catch (_) {
      final n = DateTime.now();
      return DateTime(n.year, n.month, n.day);
    }
  }

  @override
  void initState() {
    super.initState();
    _parseSalonHours();

    if (widget.leaveToEdit != null) {
      _isEditMode = true;
      // set BEFORE the first build, so the barber dropdown (which reads its
      // initial value once) shows the leave's barber
      _loadLeaveData();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final screenWidth = MediaQuery.sizeOf(context).width;
    _isWeb = screenWidth > 800;
    _isDark = context.isDarkMode;
  }

  @override
  void dispose() {
    _reasonController.dispose();
    super.dispose();
  }

  // ============================================
  // ✅ TIMEZONE HELPERS
  // ============================================

  String _formatTimeOfDay(TimeOfDay time) {
    final hour =
        time.hour == 0 ? 12 : (time.hour > 12 ? time.hour - 12 : time.hour);
    final minute = time.minute.toString().padLeft(2, '0');
    final period = time.hour >= 12 ? 'PM' : 'AM';
    return '$hour:$minute $period';
  }

  TimeOfDay _convertSalonTimeToUserTime(TimeOfDay salonTime) {
    if (_isSameTimezone) return salonTime;
    if (widget.userTimezone.isEmpty) return salonTime;
    try {
      return TimezoneService.convertTimeOfDayBetweenTimezones(
        salonTime,
        fromTimezone: _effectiveSalonTimezone,
        toTimezone: widget.userTimezone,
      );
    } catch (e) {
      debugPrint('❌ Error converting salon time: $e');
      return salonTime;
    }
  }

  /// ✅ FIXED: uses direct `utcToTimeOfDayWithTimezone` (no string parsing)
  void _parseSalonHours() {
    if (widget.salonOpenTimeUtc != null) {
      try {
        final openTime = TimezoneService.utcToTimeOfDayWithTimezone(
          widget.salonOpenTimeUtc!,
          _effectiveSalonTimezone,
        );
        _minLocalTime = openTime;
        _startLocalTime = openTime;
      } catch (e) {
        debugPrint('Error parsing salon open time: $e');
      }
    }

    if (widget.salonCloseTimeUtc != null) {
      try {
        final closeTime = TimezoneService.utcToTimeOfDayWithTimezone(
          widget.salonCloseTimeUtc!,
          _effectiveSalonTimezone,
        );
        _maxLocalTime = closeTime;
        _endLocalTime = closeTime;
      } catch (e) {
        debugPrint('Error parsing salon close time: $e');
      }
    }
  }

  /// Reads the leave to edit (no setState: runs from initState).
  void _loadLeaveData() {
    final leave = widget.leaveToEdit!;

    _selectedBarberId = leave['barber_id'];
    _leaveType = leave['leave_type'] ?? 'full_day';
    _reasonController.text = leave['reason'] ?? '';
    _editLeaveId = leave['id'] as int;

    if (leave['leave_date'] != null) {
      try {
        // a plain salon-local date: NO timezone conversion
        _selectedLocalDate = _dateFromDb(leave['leave_date'].toString());
        final name = widget.holidayByDate[_dateKey(_selectedLocalDate!)];
        _isHoliday = name != null;
        _holidayName = name;
      } catch (e) {
        debugPrint('Error parsing leave_date: $e');
      }
    }

    if (leave['start_time'] != null && leave['end_time'] != null) {
      try {
        // recurring UTC time -> salon wall-clock time
        _startLocalTime = TimezoneService.utcToTimeOfDayWithTimezone(
          leave['start_time'],
          _effectiveSalonTimezone,
        );
        _endLocalTime = TimezoneService.utcToTimeOfDayWithTimezone(
          leave['end_time'],
          _effectiveSalonTimezone,
        );
      } catch (e) {
        debugPrint('Error parsing start_time/end_time: $e');
      }
    }
  }

  void _checkHoliday(DateTime localDate, {bool showSnackBar = true}) {
    final name = widget.holidayByDate[_dateKey(localDate)];

    if (mounted) {
      setState(() {
        _isHoliday = name != null;
        _holidayName = name;
      });

      if (_isHoliday && showSnackBar) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('⚠️ $_holidayName - Salon is closed on this day!'),
            backgroundColor: _isDark ? Colors.orange[800] : Colors.orange,
            duration: const Duration(seconds: 3),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  String _localTimeToUtcTimeString(TimeOfDay localTime) {
    try {
      final timeString =
          '${localTime.hour.toString().padLeft(2, '0')}:${localTime.minute.toString().padLeft(2, '0')}';
      return TimezoneService.localToUtcTimeRecurringWithTimezone(
        timeString,
        _effectiveSalonTimezone,
      );
    } catch (e) {
      debugPrint('Error converting local time to UTC: $e');
      return '${localTime.hour.toString().padLeft(2, '0')}:${localTime.minute.toString().padLeft(2, '0')}:00';
    }
  }

  @override
  Widget build(BuildContext context) {
    final screenSize = MediaQuery.sizeOf(context);

    final double maxDialogHeight = math.max(
      0.0,
      math.min(screenSize.height * 0.9, screenSize.height - 48),
    );

    final bool isCompact = maxDialogHeight < 360;

    final Widget body = Padding(
      padding: EdgeInsets.all(_isWeb ? 24 : 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_errorMessage != null) _buildErrorMessage(),
          _buildBarberSelector(),
          const SizedBox(height: 16),
          _buildDateSelector(),
          if (_isHoliday && !_isEditMode) _buildHolidayWarning(),
          const SizedBox(height: 16),
          _buildLeaveTypeSelector(),
          if (_leaveType == 'half_day' || _leaveType == 'short_leave')
            _buildTimeSection(),
          const SizedBox(height: 16),
          _buildReasonField(),
        ],
      ),
    );

    return Dialog(
      backgroundColor: _isDark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 24),
      child: Container(
        width: _isWeb ? 600 : screenSize.width * 0.95,
        constraints: BoxConstraints(maxHeight: maxDialogHeight),
        child: isCompact
            ? SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildDialogHeader(),
                    body,
                    _buildDialogActions(),
                  ],
                ),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildDialogHeader(),
                  Flexible(
                    child: SingleChildScrollView(child: body),
                  ),
                  _buildDialogActions(),
                ],
              ),
      ),
    );
  }

  Widget _buildDialogHeader() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: const BoxDecoration(
        color: AppTheme.primary,
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(16),
          topRight: Radius.circular(16),
        ),
      ),
      child: Row(
        children: [
          Icon(
            _isEditMode ? Icons.edit : Icons.beach_access,
            color: Colors.white,
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              _isEditMode ? 'Edit Leave' : 'Add Leave',
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorMessage() {
    return Container(
      padding: const EdgeInsets.all(12),
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.red.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.red.withValues(alpha: 0.3)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, color: Colors.red, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _errorMessage!,
              style: const TextStyle(color: Colors.red, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBarberSelector() {
    final isDark = _isDark;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Select Barber',
          style: TextStyle(
            fontWeight: FontWeight.bold,
            color: isDark ? Colors.white : Colors.black87,
          ),
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<String>(
          initialValue: _selectedBarberId,
          isExpanded: true,
          decoration: InputDecoration(
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide(
                color: isDark ? Colors.grey[700]! : Colors.grey[300]!,
              ),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide(
                color: isDark ? Colors.grey[700]! : Colors.grey[300]!,
              ),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: const BorderSide(color: AppTheme.primary, width: 2),
            ),
            fillColor: isDark ? const Color(0xFF2A2A2A) : Colors.white,
            filled: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 8,
            ),
          ),
          hint: Text(
            'Choose barber',
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: isDark ? Colors.white60 : Colors.grey[600],
            ),
          ),
          dropdownColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
          style: TextStyle(
            color: isDark ? Colors.white : Colors.black87,
          ),
          items: widget.barbers.map<DropdownMenuItem<String>>((b) {
            return DropdownMenuItem<String>(
              value: b['id'] as String,
              child: Text(
                b['name'] as String,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: isDark ? Colors.white : Colors.black87,
                ),
              ),
            );
          }).toList(),
          onChanged: _isEditMode
              ? null
              : (String? value) {
                  setState(() {
                    _selectedBarberId = value;
                    _errorMessage = null;
                  });
                },
        ),
      ],
    );
  }

  Widget _buildDateSelector() {
    final isDark = _isDark;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Date',
          style: TextStyle(
            fontWeight: FontWeight.bold,
            color: isDark ? Colors.white : Colors.black87,
          ),
        ),
        const SizedBox(height: 8),
        GestureDetector(
          onTap: () async {
            // the SALON's today (not the phone's); date-only arithmetic
            final today = _salonToday;
            final selected = _selectedLocalDate;
            // an old leave being edited may be in the past
            final first = (selected != null && selected.isBefore(today))
                ? selected
                : today;
            final last = DateTime(today.year + 1, today.month, today.day);

            final date = await showDatePicker(
              context: context,
              initialDate: selected ?? today,
              firstDate: first,
              lastDate: last,
              // holidays are greyed out (the salon is closed); the leave's
              // own current date stays selectable
              selectableDayPredicate: (d) {
                final key = _dateKey(d);
                final isCurrent =
                    selected != null && _dateKey(selected) == key;
                return isCurrent || !widget.holidayByDate.containsKey(key);
              },
              builder: (dateCtx, child) {
                return MediaQuery(
                  data: MediaQuery.of(dateCtx).copyWith(
                    textScaler: const TextScaler.linear(1.0),
                  ),
                  child: Theme(
                    data: Theme.of(dateCtx).copyWith(
                      colorScheme: ColorScheme(
                        brightness:
                            isDark ? Brightness.dark : Brightness.light,
                        primary: AppTheme.primary,
                        onPrimary: Colors.white,
                        secondary: AppTheme.primary,
                        onSecondary: Colors.white,
                        error: Colors.red,
                        onError: Colors.white,
                        surface:
                            isDark ? const Color(0xFF1E1E1E) : Colors.white,
                        onSurface: isDark ? Colors.white : Colors.black87,
                      ),
                      dialogTheme: DialogThemeData(
                        backgroundColor:
                            isDark ? const Color(0xFF1E1E1E) : Colors.white,
                      ),
                    ),
                    child: _ShortViewportGuard(child: child!),
                  ),
                );
              },
            );
            if (date != null && mounted) {
              final picked = _dateOnly(date);
              setState(() {
                _selectedLocalDate = picked;
                _errorMessage = null;
              });
              _checkHoliday(picked);
            }
          },
          child: Container(
            padding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            decoration: BoxDecoration(
              border: Border.all(
                color: _isHoliday && !_isEditMode
                    ? Colors.orange
                    : (isDark ? Colors.grey[700]! : Colors.grey[300]!),
                width: _isHoliday && !_isEditMode ? 2 : 1,
              ),
              borderRadius: BorderRadius.circular(8),
              color: _isHoliday && !_isEditMode
                  ? Colors.orange.withValues(alpha: 0.05)
                  : (isDark ? const Color(0xFF2A2A2A) : null),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.calendar_today,
                  size: 16,
                  color: _isHoliday && !_isEditMode
                      ? Colors.orange
                      : (isDark ? Colors.white60 : Colors.grey[600]),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _selectedLocalDate != null
                            ? DateFormat(
                                'EEEE, MMM d, yyyy',
                              ).format(_selectedLocalDate!)
                            : 'Select date',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: _selectedLocalDate != null
                              ? (isDark ? Colors.white : Colors.black)
                              : (isDark
                                  ? Colors.white70
                                  : Colors.grey[500]),
                          fontWeight: _isHoliday && !_isEditMode
                              ? FontWeight.w500
                              : FontWeight.normal,
                        ),
                      ),
                      if (_isHoliday &&
                          !_isEditMode &&
                          _holidayName != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            '⚠️ $_holidayName - Salon closed',
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.orange,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildHolidayWarning() {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: Colors.orange.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Colors.orange.withValues(alpha: 0.3)),
        ),
        child: const Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.info_outline, size: 16, color: Colors.orange),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'The salon is closed on this day due to holiday. '
                'Leave requests on holidays are not allowed.',
                style: TextStyle(fontSize: 12, color: Colors.orange),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLeaveTypeSelector() {
    final isDark = _isDark;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Leave Type',
          style: TextStyle(
            fontWeight: FontWeight.bold,
            color: isDark ? Colors.white : Colors.black87,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _buildTypeChip(
              'Full Day',
              'full_day',
              Icons.calendar_month,
              Colors.purple,
            ),
            _buildTypeChip(
              'Half Day',
              'half_day',
              Icons.access_time,
              Colors.blue,
            ),
            _buildTypeChip(
                'Emergency', 'emergency', Icons.warning, Colors.red),
            _buildTypeChip(
              'Short Leave',
              'short_leave',
              Icons.timer,
              Colors.green,
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildTypeChip(
    String label,
    String value,
    IconData icon,
    Color color,
  ) {
    final isDark = _isDark;
    final isSelected = _leaveType == value;

    return FilterChip(
      label: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: isSelected ? Colors.white : color),
          const SizedBox(width: 4),
          Text(
            label,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              color: isSelected
                  ? Colors.white
                  : (isDark ? Colors.white : Colors.black87),
            ),
          ),
        ],
      ),
      selected: isSelected,
      onSelected: (selected) {
        setState(() {
          _leaveType = value;
          _errorMessage = null;
        });
      },
      backgroundColor:
          isDark ? const Color(0xFF2A2A2A) : Colors.grey[100],
      selectedColor: color,
      checkmarkColor: Colors.white,
      showCheckmark: false,
    );
  }

  Widget _buildTimeSection() {
    final isDark = _isDark;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 16),
        Text(
          'Select Time',
          style: TextStyle(
            fontWeight: FontWeight.bold,
            color: isDark ? Colors.white : Colors.black87,
          ),
        ),
        const SizedBox(height: 8),
        if (_minLocalTime != null && _maxLocalTime != null)
          _buildSalonHoursInfo(),
        Container(
          margin: const EdgeInsets.only(bottom: 8),
          child: _isWeb
              ? Row(
                  children: [
                    Expanded(
                      child: _buildTimePicker(
                        label: 'Start Time',
                        time: _startLocalTime,
                        onTimeSelected: (TimeOfDay newTime) {
                          setState(() => _startLocalTime = newTime);
                        },
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _buildTimePicker(
                        label: 'End Time',
                        time: _endLocalTime,
                        onTimeSelected: (TimeOfDay newTime) {
                          setState(() => _endLocalTime = newTime);
                        },
                      ),
                    ),
                  ],
                )
              : Column(
                  children: [
                    _buildTimePicker(
                      label: 'Start Time',
                      time: _startLocalTime,
                      onTimeSelected: (TimeOfDay newTime) {
                        setState(() => _startLocalTime = newTime);
                      },
                    ),
                    const SizedBox(height: 12),
                    _buildTimePicker(
                      label: 'End Time',
                      time: _endLocalTime,
                      onTimeSelected: (TimeOfDay newTime) {
                        setState(() => _endLocalTime = newTime);
                      },
                    ),
                  ],
                ),
        ),
        // the same hours on the user's clock (reference only)
        if (!_isSameTimezone)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              'Your time: ${_formatTimeOfDay(_convertSalonTimeToUserTime(_startLocalTime))} - ${_formatTimeOfDay(_convertSalonTimeToUserTime(_endLocalTime))}',
              style: TextStyle(
                fontSize: 11,
                fontStyle: FontStyle.italic,
                color: _isDark ? Colors.blue[300] : Colors.blue[700],
              ),
            ),
          ),
        if (_leaveType == 'short_leave')
          _buildInfoCard(
            icon: Icons.timer,
            color: Colors.green,
            message: 'Maximum 2 hours for short leave',
          )
        else if (_leaveType == 'half_day')
          _buildInfoCard(
            icon: Icons.access_time,
            color: Colors.blue,
            message: 'Half day should be approximately 4 hours',
          ),
      ],
    );
  }

  Widget _buildSalonHoursInfo() {
    final userStart = _convertSalonTimeToUserTime(_minLocalTime!);
    final userEnd = _convertSalonTimeToUserTime(_maxLocalTime!);
    final hasUserTime = !_isSameTimezone;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Colors.blue.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.info, size: 16, color: Colors.blue),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Salon hours: ${_formatTimeOfDay(_minLocalTime!)} - ${_formatTimeOfDay(_maxLocalTime!)}',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: Colors.blue),
                ),
              ),
            ],
          ),
          if (hasUserTime)
            Padding(
              padding: const EdgeInsets.only(top: 4, left: 24),
              child: Text(
                'Your time: ${_formatTimeOfDay(userStart)} - ${_formatTimeOfDay(userEnd)}',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontStyle: FontStyle.italic,
                  color: _isDark ? Colors.blue[300] : Colors.blue[700],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildInfoCard({
    required IconData icon,
    required Color color,
    required String message,
  }) {
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(fontSize: 12, color: color),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTimePicker({
    required String label,
    required TimeOfDay time,
    required Function(TimeOfDay) onTimeSelected,
  }) {
    final isDark = _isDark;

    return GestureDetector(
      onTap: () async {
        final TimeOfDay? picked = await showTimePicker(
          context: context,
          initialTime: time,
          builder: (timeCtx, child) {
            return MediaQuery(
              data: MediaQuery.of(
                timeCtx,
              ).copyWith(alwaysUse24HourFormat: false),
              child: child!,
            );
          },
        );
        if (picked != null && mounted) {
          onTimeSelected(picked);
        }
      },
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          border: Border.all(
            color: isDark ? Colors.grey[700]! : Colors.grey[300]!,
          ),
          borderRadius: BorderRadius.circular(8),
          color: isDark ? const Color(0xFF2A2A2A) : Colors.white,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                color: isDark ? Colors.white60 : Colors.grey[600],
              ),
            ),
            const SizedBox(height: 4),
            Text(
              _formatTimeOfDay(time),
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: FontWeight.w500,
                color: isDark ? Colors.white : Colors.black87,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildReasonField() {
    final isDark = _isDark;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Reason',
          style: TextStyle(
            fontWeight: FontWeight.bold,
            color: isDark ? Colors.white : Colors.black87,
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _reasonController,
          maxLines: 3,
          style: TextStyle(
            color: isDark ? Colors.white : Colors.black87,
          ),
          decoration: InputDecoration(
            hintText: 'Enter reason for leave',
            hintStyle: TextStyle(
              color: isDark ? Colors.white70 : Colors.grey[500],
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide(
                color: isDark ? Colors.grey[700]! : Colors.grey[300]!,
              ),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide(
                color: isDark ? Colors.grey[700]! : Colors.grey[300]!,
              ),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide:
                  const BorderSide(color: AppTheme.primary, width: 2),
            ),
            fillColor: isDark ? const Color(0xFF2A2A2A) : Colors.white,
            filled: true,
          ),
        ),
      ],
    );
  }

  Widget _buildDialogActions() {
    final isDark = _isDark;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF2A2A2A) : Colors.grey[50],
        borderRadius: const BorderRadius.only(
          bottomLeft: Radius.circular(16),
          bottomRight: Radius.circular(16),
        ),
        border: Border(
          top: BorderSide(
            color: isDark ? Colors.grey[800]! : Colors.grey[300]!,
          ),
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(
              'Cancel',
              style: TextStyle(
                color: isDark ? Colors.white60 : Colors.grey[600],
              ),
            ),
          ),
          const SizedBox(width: 12),
          ElevatedButton(
            onPressed: _selectedBarberId != null &&
                    _selectedLocalDate != null &&
                    !_isLoading &&
                    (!_isHoliday || _isEditMode)
                ? _saveLeave
                : null,
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.primary,
              foregroundColor: Colors.white,
              padding:
                  const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
            ),
            child: _isLoading
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      color: Colors.white,
                      strokeWidth: 2,
                    ),
                  )
                : Text(_isEditMode ? 'Update' : 'Save'),
          ),
        ],
      ),
    );
  }

  Future<void> _saveLeave() async {
    if (!mounted) return;
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      if (_isHoliday && !_isEditMode) {
        setState(() {
          _errorMessage = 'Cannot add leave on a holiday. The salon is closed.';
          _isLoading = false;
        });
        return;
      }

      if (_leaveType == 'half_day' || _leaveType == 'short_leave') {
        final startMinutes = _minOfDay(_startLocalTime);
        // an END at 12:00 AM means midnight (24:00)
        final endMinutes = _minOfDay(_endLocalTime, isEnd: true);

        if (_minLocalTime != null) {
          final minMinutes = _minOfDay(_minLocalTime!);
          if (startMinutes < minMinutes) {
            setState(() {
              _errorMessage =
                  'Start time cannot be before salon opening time';
              _isLoading = false;
            });
            return;
          }
        }

        if (_maxLocalTime != null) {
          final maxMinutes = _minOfDay(_maxLocalTime!, isEnd: true);
          if (endMinutes > maxMinutes) {
            setState(() {
              _errorMessage =
                  'End time cannot be after salon closing time';
              _isLoading = false;
            });
            return;
          }
        }

        if (startMinutes >= endMinutes) {
          setState(() {
            _errorMessage = 'Start time must be before end time';
            _isLoading = false;
          });
          return;
        }

        final durationMinutes = endMinutes - startMinutes;

        if (_leaveType == 'half_day') {
          if (durationMinutes < 180 || durationMinutes > 300) {
            setState(() {
              _errorMessage =
                  'Half day should be approximately 4 hours (3-5 hours range)';
              _isLoading = false;
            });
            return;
          }
        } else if (_leaveType == 'short_leave') {
          if (durationMinutes > 120) {
            setState(() {
              _errorMessage = 'Short leave cannot exceed 2 hours';
              _isLoading = false;
            });
            return;
          }
          if (durationMinutes < 15) {
            setState(() {
              _errorMessage =
                  'Short leave must be at least 15 minutes';
              _isLoading = false;
            });
            return;
          }
        }
      }

      // the leave date is a plain salon-local date: saved as it is
      final dateStr = _dateKey(_selectedLocalDate!);

      if (!_isEditMode) {
        final existingLeave = await supabase
            .from('barber_leaves')
            .select('id')
            .eq('barber_id', _selectedBarberId!)
            .eq('leave_date', dateStr)
            .limit(1);

        if ((existingLeave as List).isNotEmpty) {
          setState(() {
            _errorMessage =
                'This barber already has a leave on this date.';
            _isLoading = false;
          });
          return;
        }
      }

      final currentUser = supabase.auth.currentUser;
      if (currentUser == null) throw Exception('No authenticated user');

      String? startTimeUtc;
      String? endTimeUtc;

      if (_leaveType == 'half_day' || _leaveType == 'short_leave') {
        startTimeUtc = _localTimeToUtcTimeString(_startLocalTime);
        endTimeUtc = _localTimeToUtcTimeString(_endLocalTime);
      }

      Map<String, dynamic> leaveData = {
        'barber_id': _selectedBarberId!,
        'salon_id': int.parse(widget.salonId),
        'leave_date': dateStr,
        'leave_type': _leaveType,
        'reason': _reasonController.text.trim(),
        'status': _isEditMode ? widget.leaveToEdit!['status'] : 'pending',
        'start_time': startTimeUtc,
        'end_time': endTimeUtc,
      };

      if (_isEditMode) {
        await supabase
            .from('barber_leaves')
            .update(leaveData)
            .eq('id', _editLeaveId);
      } else {
        await supabase.from('barber_leaves').insert(leaveData);
      }

      if (mounted) {
        Navigator.pop(context, {
          'success': true,
          'leave_id': _editLeaveId,
          'barber_id': _selectedBarberId,
          'barber_name': widget.barbers.firstWhere(
            (b) => b['id'] == _selectedBarberId,
            orElse: () => {'name': 'Unknown'},
          )['name'],
          'leave_date': dateStr,
          'leave_type': _leaveType,
          'reason': _reasonController.text.trim(),
          'start_time': startTimeUtc,
          'end_time': endTimeUtc,
          // an APPROVED leave that was changed may now cover other bookings
          'needs_handling':
              _isEditMode && widget.leaveToEdit!['status'] == 'approved',
        });
      }
    } catch (e) {
      debugPrint('❌ Error saving leave: $e');

      if (e.toString().contains('duplicate key') ||
          e.toString().contains('23505')) {
        setState(() {
          _errorMessage =
              'This barber already has a leave on this date.';
          _isLoading = false;
        });
      } else {
        setState(() {
          _errorMessage = 'Error saving leave: ${e.toString()}';
          _isLoading = false;
        });
      }
    }
  }
}