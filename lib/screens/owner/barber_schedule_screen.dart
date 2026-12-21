import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../services/timezone_service.dart';
import '../../extensions/context_extensions.dart';
import '../../theme/app_theme.dart';

// =====================================================================
// BARBER SCHEDULES
//
// TIME MODEL
//  - Every time on this screen is the SALON's own wall-clock time (salons
//    .timezone). Recurring times (schedules, breaks, special schedules,
//    special breaks) are stored as UTC TIME converted with the reference
//    date 2024-01-01 (TimezoneService *Recurring* methods), so they always
//    read back as the same wall-clock time, also on DST days.
//  - The user's own timezone is only a display reference ("Your time").
//  - Special schedule / special break dates are plain salon-local dates.
//    "Today" in the date picker is the SALON's today, not the phone's.
//  - A closing time of 12:00 AM means "until midnight" (24:00).
//  - The salon's timezone must be really loaded before anything is shown or
//    saved: a guessed timezone would show and SAVE wrong times, so the
//    screen shows an error with Retry instead.
//
// HOW THE DATABASE USES THESE ROWS (barber_work_window)
//  - Order: salon holiday -> full-day leave -> special schedule -> normal
//    weekly schedule -> salon hours. A SALON HOLIDAY WINS OVER EVERYTHING:
//    a special schedule / special break on a holiday is never applied, so
//    holiday dates are greyed out in the date picker and flagged in the list.
//  - The barber window is always cut to the salon's open / close time of
//    THAT date (a salon can have special hours on a date).
//  - A weekday WITHOUT a schedule row = the barber works the full salon
//    hours. A special schedule replaces the weekly one for its date; a
//    special break replaces ALL normal breaks of its date.
//  - Breaks are unique per (barber, weekday, TYPE) and special breaks per
//    (barber, date, TYPE): lunch + tea + custom can all exist on one day.
//
// BOOKINGS ARE NEVER MOVED AUTOMATICALLY
//  - Before a change can leave existing bookings outside the barber's
//    availability (day off, shorter hours, a new break, removing a special
//    schedule / break) the database RPC get_schedule_affected_appointments
//    lists them and the owner must confirm (warning dialog).
// =====================================================================

// ============================================
// SHARED CONSTANTS & HELPERS
// ============================================

const Map<int, String> _kDayNames = {
  1: 'Monday',
  2: 'Tuesday',
  3: 'Wednesday',
  4: 'Thursday',
  5: 'Friday',
  6: 'Saturday',
  7: 'Sunday',
};

const List<Map<String, dynamic>> _kDays = [
  {'id': 1, 'name': 'Monday'},
  {'id': 2, 'name': 'Tuesday'},
  {'id': 3, 'name': 'Wednesday'},
  {'id': 4, 'name': 'Thursday'},
  {'id': 5, 'name': 'Friday'},
  {'id': 6, 'name': 'Saturday'},
  {'id': 7, 'name': 'Sunday'},
];

/// ✅ Default salon timezone (DB default — NOT user timezone!)
const String _kDefaultSalonTimezone = 'Asia/Colombo';

/// ✅ Safe fallback for salon open time
const TimeOfDay _kDefaultOpenTime = TimeOfDay(hour: 9, minute: 0);

/// ✅ Safe fallback for salon close time
const TimeOfDay _kDefaultCloseTime = TimeOfDay(hour: 18, minute: 0);

String _initialOf(dynamic name) {
  final s = (name ?? '').toString().trim();
  return s.isEmpty ? '?' : s[0].toUpperCase();
}

/// Minutes since midnight. An END time at 12:00 AM means 24:00 (midnight).
int _minOfDay(TimeOfDay t, {bool isEnd = false}) {
  final m = t.hour * 60 + t.minute;
  return (isEnd && m == 0) ? 1440 : m;
}

bool _isEndAfterStart(TimeOfDay start, TimeOfDay end) {
  return _minOfDay(end, isEnd: true) > _minOfDay(start);
}

/// "9:30 AM"
String _formatTod(TimeOfDay time) {
  final hour = time.hour == 0
      ? 12
      : (time.hour > 12 ? time.hour - 12 : time.hour);
  final minute = time.minute.toString().padLeft(2, '0');
  final period = time.hour >= 12 ? 'PM' : 'AM';
  return '$hour:$minute $period';
}

/// minutes since midnight -> TimeOfDay (1440 = 12:00 AM)
TimeOfDay _minToTod(int m) => TimeOfDay(hour: (m ~/ 60) % 24, minute: m % 60);

/// date-only key (maps / sets of salon-local dates)
DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

/// A readable message for a database error. A unique-key clash (23505) gets
/// the message that fits the screen it happened on.
String _dbErrorMessage(Object e, String duplicateMessage) {
  if (e is PostgrestException) {
    if (e.code == '23505') return duplicateMessage;
    // a rule raised by the database itself (RAISE EXCEPTION) is readable
    if (e.code == 'P0001' && e.message.isNotEmpty) return e.message;
  }
  return 'Could not save. Please check your connection and try again.';
}

void _showDialogError(BuildContext context, bool isDark, String message) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(message),
      backgroundColor: isDark ? Colors.red[700] : Colors.red,
      behavior: SnackBarBehavior.floating,
    ),
  );
}

// ============================================
// ✅ SALON DAY INFO (holiday / special salon hours of ONE date)
// ============================================

class _SalonDayInfo {
  final bool isHoliday;
  final String? reason;
  final bool hasSpecial;
  final TimeOfDay? open;
  final TimeOfDay? close;

  const _SalonDayInfo({
    required this.isHoliday,
    required this.reason,
    required this.hasSpecial,
    required this.open,
    required this.close,
  });
}

/// The salon's opening hours / holiday state on [date] (database function
/// get_salon_day_info). Returns null when it can not be read (the screen then
/// falls back to the normal salon hours).
Future<_SalonDayInfo?> _loadSalonDayInfo(
  SupabaseClient supabase,
  int salonId,
  DateTime date,
) async {
  try {
    final result = await supabase.rpc(
      'get_salon_day_info',
      params: {
        'p_salon_id': salonId,
        'p_date': DateFormat('yyyy-MM-dd').format(date),
      },
    );
    final list = result as List;
    if (list.isEmpty) return null;
    final r = Map<String, dynamic>.from(list.first as Map);
    final openMin = (r['open_min'] as num?)?.toInt();
    final closeMin = (r['close_min'] as num?)?.toInt();
    return _SalonDayInfo(
      isHoliday: r['is_holiday'] == true,
      reason: r['reason']?.toString(),
      hasSpecial: r['has_special'] == true,
      open: openMin == null ? null : _minToTod(openMin),
      close: closeMin == null ? null : _minToTod(closeMin),
    );
  } catch (e) {
    debugPrint('⚠️ get_salon_day_info not available: $e');
    return null;
  }
}

// ============================================
// ✅ SCHEDULE IMPACT CHECK + WARNING DIALOG
// ============================================

class _ImpactResult {
  final List<Map<String, dynamic>> items;
  // the database function is not installed yet (do not block the owner)
  final bool missing;
  // the check itself failed
  final bool failed;

  const _ImpactResult({
    this.items = const [],
    this.missing = false,
    this.failed = false,
  });
}

/// Existing bookings that a change would leave outside the barber's
/// availability (database function get_schedule_affected_appointments).
///
/// mode:
///  - 'window'                  new working hours (or [off] = day off) for a
///                              weekday ([dayOfWeek]) or one date ([date])
///  - 'break'                   a new / changed break interval
///  - 'revert_special_schedule' the special schedule of [date] is removed:
///                              the normal weekly schedule applies again
///  - 'revert_special_break'    the special break of [date] is removed: the
///                              normal breaks of that weekday apply again
Future<_ImpactResult> _loadImpacts({
  required SupabaseClient supabase,
  required int salonId,
  required String barberId,
  required String mode,
  int? dayOfWeek,
  DateTime? date,
  String? newStartUtc,
  String? newEndUtc,
  bool off = false,
}) async {
  try {
    final rows = await supabase
        .rpc(
          'get_schedule_affected_appointments',
          params: {
            'p_barber_id': barberId,
            'p_salon_id': salonId,
            'p_mode': mode,
            'p_day_of_week': dayOfWeek,
            'p_date': date == null
                ? null
                : DateFormat('yyyy-MM-dd').format(date),
            'p_new_start': newStartUtc,
            'p_new_end': newEndUtc,
            'p_off': off,
          },
        )
        .timeout(const Duration(seconds: 20));

    final list = (rows as List)
        .map((r) => Map<String, dynamic>.from(r as Map))
        .toList();
    return _ImpactResult(items: list);
  } on PostgrestException catch (e) {
    final bool missing =
        e.code == 'PGRST202' ||
        e.code == '42883' ||
        e.message.contains('get_schedule_affected_appointments');
    debugPrint('⚠️ Impact check ${missing ? "not installed" : "failed"}: $e');
    return _ImpactResult(missing: missing, failed: !missing);
  } catch (e) {
    debugPrint('⚠️ Impact check failed: $e');
    return const _ImpactResult(failed: true);
  }
}

Future<bool> _showImpactDialog(
  BuildContext context,
  bool isDark,
  String title,
  String confirmLabel,
  List<Map<String, dynamic>> items,
) async {
  final r = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ImpactDialog(
      isDark: isDark,
      title: title,
      confirmLabel: confirmLabel,
      items: items,
    ),
  );
  return r == true;
}

/// true = go ahead with the change.
/// No affected bookings (or the check is not installed) -> true at once.
/// Affected bookings -> the warning dialog decides.
/// The check failed -> asks whether to continue anyway.
Future<bool> _confirmImpact({
  required BuildContext context,
  required SupabaseClient supabase,
  required bool isDark,
  required int salonId,
  required String barberId,
  required String mode,
  int? dayOfWeek,
  DateTime? date,
  String? newStartUtc,
  String? newEndUtc,
  bool off = false,
  required String title,
  required String confirmLabel,
}) async {
  final r = await _loadImpacts(
    supabase: supabase,
    salonId: salonId,
    barberId: barberId,
    mode: mode,
    dayOfWeek: dayOfWeek,
    date: date,
    newStartUtc: newStartUtc,
    newEndUtc: newEndUtc,
    off: off,
  );
  if (!context.mounted) return false;

  if (r.missing) return true;

  if (r.failed) {
    final go = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          'Could not check the bookings',
          style: TextStyle(color: isDark ? Colors.white : Colors.black87),
        ),
        content: Text(
          'The existing bookings on the affected days could not be checked. '
          'Continue anyway?',
          style: TextStyle(color: isDark ? Colors.white70 : Colors.black87),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    return go == true;
  }

  if (r.items.isEmpty) return true;

  return _showImpactDialog(context, isDark, title, confirmLabel, r.items);
}

/// Warning dialog: the bookings that the change leaves outside the barber's
/// availability. They are NOT moved or cancelled automatically.
class _ImpactDialog extends StatelessWidget {
  final bool isDark;
  final String title;
  final String confirmLabel;
  final List<Map<String, dynamic>> items;

  const _ImpactDialog({
    required this.isDark,
    required this.title,
    required this.confirmLabel,
    required this.items,
  });

  static const int _maxShown = 40;

  String _reasonText(String? r) {
    switch (r) {
      case 'day_off':
        return 'Employee off';
      case 'outside_hours':
        return 'Outside new hours';
      case 'break_overlap':
        return 'Overlaps break';
      default:
        return 'Affected';
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final shown = items.take(_maxShown).toList();
    final extra = items.length - shown.length;

    final Map<String, List<Map<String, dynamic>>> byDate = {};
    for (final it in shown) {
      byDate.putIfAbsent(it['appointment_date'].toString(), () => []).add(it);
    }
    final dates = byDate.keys.toList()..sort();

    final textColor = isDark ? Colors.white : Colors.black87;
    final subColor = isDark ? Colors.white60 : Colors.grey[600]!;

    return Dialog(
      backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 24),
      child: Container(
        width: context.isWeb ? 520 : size.width * 0.94,
        constraints: BoxConstraints(maxHeight: size.height * 0.85),
        padding: EdgeInsets.all(context.isWeb ? 24 : 16),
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
                    Icons.warning_amber_rounded,
                    color: Colors.orange,
                    size: 24,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: textColor,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              '${items.length} booking${items.length == 1 ? '' : 's'} will be affected.',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: isDark ? Colors.orange[300] : Colors.orange[800],
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'These bookings are NOT moved or cancelled automatically. '
              'The employee will not be bookable at these times, so contact the '
              'customers and move or cancel the bookings yourself.',
              style: TextStyle(fontSize: 12, color: subColor),
            ),
            const SizedBox(height: 12),
            Flexible(
              child: Container(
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
                    for (final d in dates) ...[
                      Padding(
                        padding: const EdgeInsets.only(top: 4, bottom: 6),
                        child: Text(
                          DateFormat('EEEE, MMM dd').format(DateTime.parse(d)),
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: AppTheme.primary,
                          ),
                        ),
                      ),
                      for (final it in byDate[d]!)
                        _buildItem(it, textColor, subColor),
                    ],
                    if (extra > 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          '+ $extra more booking${extra == 1 ? '' : 's'}',
                          style: TextStyle(fontSize: 12, color: subColor),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  style: TextButton.styleFrom(foregroundColor: subColor),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: () => Navigator.pop(context, true),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.orange[700],
                    foregroundColor: Colors.white,
                  ),
                  child: Text(confirmLabel),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildItem(Map<String, dynamic> it, Color textColor, Color subColor) {
    final int s = (it['start_min'] as num?)?.toInt() ?? 0;
    final int e = (it['end_min'] as num?)?.toInt() ?? 0;
    final bool isVip = it['is_vip'] == true;
    final String name = (it['customer_name'] ?? '').toString();
    final String child = (it['child_name'] ?? '').toString();
    final String number = (it['booking_number'] ?? '').toString();

    final who = [
      if (name.isNotEmpty) name,
      if (child.isNotEmpty) '(for $child)',
    ].join(' ');
    final sub = [
      if (number.isNotEmpty) '#$number',
      if (who.isNotEmpty) who,
    ].join(' · ');

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            isVip ? Icons.star : Icons.event,
            size: 16,
            color: isVip ? Colors.amber[700] : subColor,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${_formatTod(_minToTod(s))} - ${_formatTod(_minToTod(e))}${isVip ? '  ⭐ VIP' : ''}',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: textColor,
                  ),
                ),
                if (sub.isNotEmpty)
                  Text(sub, style: TextStyle(fontSize: 11, color: subColor)),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.orange.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              _reasonText(it['reason']?.toString()),
              style: TextStyle(
                fontSize: 10,
                color: isDark ? Colors.orange[300] : Colors.orange[800],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class BarberScheduleScreen extends StatefulWidget {
  final String? salonId;

  const BarberScheduleScreen({super.key, this.salonId});

  @override
  State<BarberScheduleScreen> createState() => _BarberScheduleScreenState();
}

class _BarberScheduleScreenState extends State<BarberScheduleScreen>
    with WidgetsBindingObserver {
  final supabase = Supabase.instance.client;

  bool _isLoading = true;
  // set when the salon settings / schedules could not be loaded
  String? _loadError;
  List<Map<String, dynamic>> _barbers = [];
  List<Map<String, dynamic>> _schedules = [];
  List<Map<String, dynamic>> _specialSchedules = [];
  List<Map<String, dynamic>> _specialBreaks = [];
  Map<String, List<Map<String, dynamic>>> _groupedSchedules = {};
  Map<String, List<Map<String, dynamic>>> _groupedBreaks = {};
  Map<String, List<Map<String, dynamic>>> _groupedSpecialSchedules = {};
  Map<String, List<Map<String, dynamic>>> _groupedSpecialBreaks = {};

  // upcoming salon holidays (date-only key -> name). The salon is closed on
  // these days: a special schedule / special break there is never applied.
  Map<DateTime, String> _holidays = {};

  final ValueNotifier<int> _dataVersion = ValueNotifier<int>(0);

  // ============================================
  // TIMEZONE VARIABLES
  // ============================================
  String _salonTimezone = _kDefaultSalonTimezone;
  String _userTimezone = '';
  // true only after the salon row was really read (never guess the timezone)
  bool _salonLoaded = false;

  TimeOfDay? _salonOpenTime;
  TimeOfDay? _salonCloseTime;

  // ============================================
  // RESPONSIVE VARIABLES
  // ============================================
  bool _isWeb = false;
  bool _isDark = false;
  bool _isMobile = false;

  final Map<int, String> _dayNames = _kDayNames;

  final List<Map<String, dynamic>> _breakTypes = [
    {'id': 'lunch', 'name': '🍽️ Lunch Break', 'icon': Icons.lunch_dining},
    {'id': 'tea', 'name': '☕ Tea Break', 'icon': Icons.coffee},
    {'id': 'custom', 'name': '📝 Custom Break', 'icon': Icons.free_breakfast},
  ];

  // max content width on web (stats + cards are centered inside this)
  static const double _kMaxContentWidth = 1300;

  final ScrollController _scrollController = ScrollController();

  String get _effectiveSalonTimezone {
    return _salonTimezone.isNotEmpty ? _salonTimezone : _kDefaultSalonTimezone;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _initializeTimezones();
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final size = MediaQuery.sizeOf(context);
    _isWeb = size.width > 800;
    _isMobile = size.width < 600;
    _isDark = context.isDarkMode;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshUserTimezone();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scrollController.dispose();
    _dataVersion.dispose();
    super.dispose();
  }

  // ============================================
  // ✅ TIMEZONE INITIALIZATION
  // ============================================

  /// The user's timezone (display reference only): the saved setting first,
  /// then the cached one, then the device.
  Future<String> _readUserTimezone() async {
    final prefs = await SharedPreferences.getInstance();
    final tz =
        prefs.getString(TimezoneService.kUserTimezone) ??
        prefs.getString(TimezoneService.kCachedTimezone) ??
        TimezoneService.getCurrentTimezone();
    return tz.isEmpty ? _kDefaultSalonTimezone : tz;
  }

  Future<void> _initializeTimezones() async {
    await TimezoneService.initialize();

    _userTimezone = await _readUserTimezone();
    await TimezoneService.setTimezone(_userTimezone);

    debugPrint('✅ User timezone: $_userTimezone');
    debugPrint('✅ User timezone display: ${_getUserTimezoneDisplay()}');

    await _loadData();
  }

  /// The user changed the timezone setting: only the "Your time" reference
  /// changes (all schedule times are the salon's own time).
  Future<void> _refreshUserTimezone() async {
    try {
      final tz = await _readUserTimezone();
      if (!mounted || tz == _userTimezone) return;
      await TimezoneService.setTimezone(tz);
      if (!mounted) return;
      setState(() => _userTimezone = tz);
      _dataVersion.value++;
    } catch (e) {
      debugPrint('❌ Error refreshing user timezone: $e');
    }
  }

  // ============================================
  // ✅ TIMEZONE CONVERSION HELPERS
  // ============================================

  String _formatUtcToLocalTime(String? utcTime) {
    if (utcTime == null || utcTime.isEmpty) return '--:--';

    try {
      return TimezoneService.utcToLocalTimeRecurringWithTimezone(
        utcTime,
        _effectiveSalonTimezone,
      );
    } catch (e) {
      debugPrint('❌ Error in _formatUtcToLocalTime: $e');
      return '--:--';
    }
  }

  TimeOfDay _utcToLocalTimeOfDay(String utcTime) {
    return TimezoneService.utcToTimeOfDayWithTimezone(
      utcTime,
      _effectiveSalonTimezone,
    );
  }

  String _getUserTimezoneDisplay() {
    if (_userTimezone.isEmpty) return '';
    return TimezoneService.getFullTimezoneDisplayFor(_userTimezone);
  }

  bool get _isSameTimezone {
    if (_salonTimezone.isEmpty || _userTimezone.isEmpty) return true;
    return _salonTimezone == _userTimezone;
  }

  // ============================================
  // ✅ CONVERT SALON TIME → USER TIME (Reference)
  // ============================================

  TimeOfDay _convertSalonTimeToUserTime(TimeOfDay salonTime) {
    if (_isSameTimezone) return salonTime;
    if (_userTimezone.isEmpty) return salonTime;
    try {
      return TimezoneService.convertTimeOfDayBetweenTimezones(
        salonTime,
        fromTimezone: _effectiveSalonTimezone,
        toTimezone: _userTimezone,
      );
    } catch (e) {
      debugPrint('❌ Error in _convertSalonTimeToUserTime: $e');
      return salonTime;
    }
  }

  String _formatTimeOfDay(TimeOfDay time) => _formatTod(time);

  String _formatUtcToUserTime(String? utcTime) {
    if (utcTime == null || utcTime.isEmpty) return '';
    if (_isSameTimezone) return '';
    if (_userTimezone.isEmpty) return '';

    try {
      return TimezoneService.utcToLocalTimeRecurringWithTimezone(
        utcTime,
        _userTimezone,
      );
    } catch (e) {
      debugPrint('❌ Error in _formatUtcToUserTime: $e');
      return '';
    }
  }

  // ============================================
  // SMALL UI HELPERS
  // ============================================

  void _showSnack(String message, Color color, {int seconds = 2}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: color,
        duration: Duration(seconds: seconds),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  String _formatTime(String? time) {
    return _formatUtcToLocalTime(time);
  }

  // ============================================
  // LOAD DATA
  // ============================================

  void _resetAllData() {
    _barbers = [];
    _schedules = [];
    _specialSchedules = [];
    _specialBreaks = [];
    _groupedSchedules = {};
    _groupedBreaks = {};
    _groupedSpecialSchedules = {};
    _groupedSpecialBreaks = {};
    _holidays = {};
  }

  /// Reads the salon's timezone + opening hours.
  /// Returns true when the settings are known (just loaded, or loaded
  /// earlier and this refresh failed). Returns false when they were never
  /// loaded: the timezone is NEVER guessed, because the times of the
  /// schedules would be shown and SAVED wrong.
  Future<bool> _loadSalonTimes() async {
    if (widget.salonId == null) return false;

    try {
      final salonIdInt = int.parse(widget.salonId!);
      final salonResponse = await supabase
          .from('salons')
          .select('open_time, close_time, timezone')
          .eq('id', salonIdInt)
          .maybeSingle();

      if (salonResponse == null) return _salonLoaded;

      final dbTimezone = salonResponse['timezone'] as String?;
      if (dbTimezone != null && dbTimezone.isNotEmpty) {
        _salonTimezone = dbTimezone;
      } else if (!_salonLoaded) {
        // the row exists but has no timezone: the database default applies
        _salonTimezone = _kDefaultSalonTimezone;
        debugPrint('⚠️ Salon TZ null → database default $_salonTimezone');
      }

      // (the timezone is set above, so these use the right one)
      final openTimeStr = salonResponse['open_time'] as String?;
      if (openTimeStr != null && openTimeStr.isNotEmpty) {
        _salonOpenTime = _utcToLocalTimeOfDay(openTimeStr);
      }

      final closeTimeStr = salonResponse['close_time'] as String?;
      if (closeTimeStr != null && closeTimeStr.isNotEmpty) {
        _salonCloseTime = _utcToLocalTimeOfDay(closeTimeStr);
      }

      _salonLoaded = true;
      return true;
    } catch (e) {
      debugPrint('Error loading salon times: $e');
      // keep earlier good settings on a failed refresh
      return _salonLoaded;
    }
  }

  /// Upcoming salon holidays (the salon is closed: nothing else applies).
  Future<void> _loadSalonHolidays(int salonIdInt) async {
    try {
      String todayStr;
      try {
        final n = TimezoneService.getNowInTimezone(_effectiveSalonTimezone);
        todayStr = DateFormat(
          'yyyy-MM-dd',
        ).format(DateTime(n.year, n.month, n.day));
      } catch (_) {
        todayStr = DateFormat('yyyy-MM-dd').format(DateTime.now());
      }

      final rows = await supabase
          .from('salon_holidays')
          .select('holiday_date, name')
          .eq('salon_id', salonIdInt)
          .gte('holiday_date', todayStr);

      final Map<DateTime, String> map = {};
      for (final r in rows) {
        final d = DateTime.tryParse(r['holiday_date']?.toString() ?? '');
        if (d == null) continue;
        map[_dateOnly(d)] = (r['name'] ?? 'Holiday').toString();
      }
      _holidays = map;
    } catch (e) {
      // not critical: the database still ignores schedules on holidays
      debugPrint('⚠️ Could not load salon holidays: $e');
    }
  }

  Future<void> _loadData() async {
    if (widget.salonId == null) {
      if (!mounted) return;
      setState(() {
        _resetAllData();
        _loadError = null;
        _isLoading = false;
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _loadError = null;
    });

    try {
      final salonIdInt = int.parse(widget.salonId!);

      final bool settingsOk = await _loadSalonTimes();
      if (!settingsOk) {
        if (!mounted) return;
        setState(() {
          _resetAllData();
          _loadError =
              'Could not load the business settings (timezone and opening hours).\n\nPlease check your connection and try again.';
        });
        return;
      }

      await _loadSalonHolidays(salonIdInt);

      final salonBarbersResponse = await supabase
          .from('salon_barbers')
          .select('''
          id,
          barber_id,
          status,
          profiles!inner (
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

      if (salonBarbersResponse.isEmpty) {
        if (!mounted) return;
        setState(() {
          _barbers = [];
          _schedules = [];
          _specialSchedules = [];
          _specialBreaks = [];
          _groupedSchedules = {};
          _groupedBreaks = {};
          _groupedSpecialSchedules = {};
          _groupedSpecialBreaks = {};
          _isLoading = false;
        });
        return;
      }

      final List<Map<String, dynamic>> barbersList = [];
      for (var sb in salonBarbersResponse) {
        final profile = sb['profiles'] as Map?;
        if (profile == null) continue;

        final userRoles = profile['user_roles'] as List? ?? [];
        bool isActive = false;
        for (var role in userRoles) {
          if (role['status'] == 'active') {
            isActive = true;
            break;
          }
        }

        if (!isActive) continue;

        barbersList.add({
          'id': profile['id'],
          'salon_barber_id': sb['id'],
          'name': profile['full_name'] ?? 'Unknown',
          'email': profile['email'],
          'avatar': profile['avatar_url'],
          'status': sb['status'],
        });
      }

      _barbers = barbersList;

      if (_barbers.isNotEmpty) {
        await _loadAllDataForBarbers(salonIdInt);
      }
    } catch (e) {
      debugPrint('Error loading schedules: $e');
      if (mounted && _barbers.isEmpty) {
        setState(() {
          _loadError =
              'Could not load the schedules.\n\nPlease check your connection and try again.';
        });
      } else {
        _showSnack(
          'Could not refresh. Please check your connection and try again.',
          _isDark ? Colors.red.shade700 : Colors.red,
          seconds: 4,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
        _dataVersion.value++;
      }
    }
  }

  Map<String, List<Map<String, dynamic>>> _groupByBarber(
    List<Map<String, dynamic>> rows,
  ) {
    final Map<String, List<Map<String, dynamic>>> grouped = {};
    for (var row in rows) {
      final barberId = row['barber_id'] as String;
      grouped.putIfAbsent(barberId, () => []).add(row);
    }
    return grouped;
  }

  Future<void> _loadAllDataForBarbers(int salonIdInt) async {
    final schedulesResponse = await supabase
        .from('barber_schedules')
        .select()
        .eq('salon_id', salonIdInt)
        .order('day_of_week');

    _schedules = List<Map<String, dynamic>>.from(schedulesResponse);
    _groupedSchedules = _groupByBarber(_schedules);

    final breaksResponse = await supabase
        .from('barber_breaks')
        .select()
        .eq('salon_id', salonIdInt)
        .order('day_of_week');

    _groupedBreaks = _groupByBarber(
      List<Map<String, dynamic>>.from(breaksResponse),
    );

    final specialSchedulesResponse = await supabase
        .from('barber_special_schedules')
        .select()
        .eq('salon_id', salonIdInt)
        .order('schedule_date');

    _specialSchedules = List<Map<String, dynamic>>.from(
      specialSchedulesResponse,
    );
    _groupedSpecialSchedules = _groupByBarber(_specialSchedules);

    final specialBreaksResponse = await supabase
        .from('barber_special_breaks')
        .select()
        .eq('salon_id', salonIdInt)
        .order('break_date');

    _specialBreaks = List<Map<String, dynamic>>.from(specialBreaksResponse);
    _groupedSpecialBreaks = _groupByBarber(_specialBreaks);
  }

  // ==================== UPDATE SINGLE BARBER DATA ====================

  Future<void> _updateBarberData(String barberId) async {
    try {
      final salonIdInt = int.parse(widget.salonId!);

      final schedulesResponse = await supabase
          .from('barber_schedules')
          .select()
          .eq('salon_id', salonIdInt)
          .eq('barber_id', barberId)
          .order('day_of_week');

      final breaksResponse = await supabase
          .from('barber_breaks')
          .select()
          .eq('salon_id', salonIdInt)
          .eq('barber_id', barberId)
          .order('day_of_week');

      final specialSchedulesResponse = await supabase
          .from('barber_special_schedules')
          .select()
          .eq('salon_id', salonIdInt)
          .eq('barber_id', barberId)
          .order('schedule_date');

      final specialBreaksResponse = await supabase
          .from('barber_special_breaks')
          .select()
          .eq('salon_id', salonIdInt)
          .eq('barber_id', barberId)
          .order('break_date');

      if (!mounted) return;
      setState(() {
        _groupedSchedules[barberId] = List<Map<String, dynamic>>.from(
          schedulesResponse,
        );
        _groupedBreaks[barberId] = List<Map<String, dynamic>>.from(
          breaksResponse,
        );
        _groupedSpecialSchedules[barberId] = List<Map<String, dynamic>>.from(
          specialSchedulesResponse,
        );
        _groupedSpecialBreaks[barberId] = List<Map<String, dynamic>>.from(
          specialBreaksResponse,
        );

        final otherSchedules = _schedules
            .where((s) => s['barber_id'] != barberId)
            .toList();
        _schedules = [...otherSchedules, ..._groupedSchedules[barberId]!];

        final otherSpecialSchedules = _specialSchedules
            .where((ss) => ss['barber_id'] != barberId)
            .toList();
        _specialSchedules = [
          ...otherSpecialSchedules,
          ..._groupedSpecialSchedules[barberId]!,
        ];

        final otherSpecialBreaks = _specialBreaks
            .where((sb) => sb['barber_id'] != barberId)
            .toList();
        _specialBreaks = [
          ...otherSpecialBreaks,
          ..._groupedSpecialBreaks[barberId]!,
        ];
      });
      _dataVersion.value++;
    } catch (e) {
      debugPrint('Error updating barber data: $e');
      try {
        await _loadAllDataForBarbers(int.parse(widget.salonId!));
      } catch (e2) {
        debugPrint('Error reloading all data: $e2');
      }
      if (mounted) {
        setState(() {});
        _dataVersion.value++;
      }
    }
  }

  // ==================== GENERIC DIALOG / DELETE HELPERS ====================

  Future<void> _showDialogAndRefresh({
    required Widget Function(bool isDark) dialogBuilder,
    required String barberId,
    required String successMessage,
  }) async {
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => dialogBuilder(_isDark),
    );

    if (result != null && result['success'] == true && mounted) {
      await _updateBarberData(barberId);
      if (mounted) _showSnack(successMessage, Colors.green);
    }
  }

  Future<bool?> _confirmDelete(String title, String message) {
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: _isDark ? const Color(0xFF1E1E1E) : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          title,
          style: TextStyle(color: _isDark ? Colors.white : Colors.black87),
        ),
        content: Text(
          message,
          style: TextStyle(color: _isDark ? Colors.white70 : Colors.black87),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(
              'Cancel',
              style: TextStyle(
                color: _isDark ? Colors.white60 : Colors.black87,
              ),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: TextButton.styleFrom(
              foregroundColor: _isDark ? Colors.red[300] : Colors.red,
            ),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
  }

  /// Deletes a row after a confirmation.
  /// [impactLoader]: when deleting can leave bookings without availability
  /// (a special schedule / special break goes away) the affected bookings
  /// are shown in the warning dialog INSTEAD OF the normal confirmation.
  Future<void> _deleteItem({
    required String table,
    required Map<String, dynamic> item,
    required String confirmTitle,
    required String confirmMessage,
    required String doneMessage,
    Future<_ImpactResult> Function()? impactLoader,
    Future<void> Function()? deleter,
  }) async {
    bool? confirm;

    if (impactLoader != null) {
      final r = await impactLoader();
      if (!mounted) return;
      if (!r.missing && !r.failed && r.items.isNotEmpty) {
        confirm = await _showImpactDialog(
          context,
          _isDark,
          confirmTitle,
          'Delete anyway',
          r.items,
        );
      }
    }

    confirm ??= await _confirmDelete(confirmTitle, confirmMessage);
    if (confirm != true || !mounted) return;

    try {
      if (deleter != null) {
        await deleter();
      } else {
        await supabase.from(table).delete().eq('id', item['id']);
      }
      if (!mounted) return;

      final barberId = item['barber_id'] as String?;
      if (barberId != null && barberId.isNotEmpty) {
        await _updateBarberData(barberId);
      } else {
        await _loadData();
      }
      if (mounted) _showSnack(doneMessage, Colors.orange);
    } catch (e) {
      debugPrint('Error deleting from $table: $e');
      if (mounted) {
        _showSnack('Could not delete. Please try again.', Colors.red);
      }
    }
  }

  // ==================== REGULAR SCHEDULE CRUD ====================

  Future<void> _addSchedule(String barberId) {
    return _showDialogAndRefresh(
      barberId: barberId,
      successMessage: 'Schedule added successfully',
      dialogBuilder: (isDark) => _AddScheduleDialog(
        barberId: barberId,
        salonId: widget.salonId!,
        salonTimezone: _effectiveSalonTimezone,
        userTimezone: _userTimezone,
        existingSchedules: _groupedSchedules[barberId] ?? [],
        defaultOpenTime: _salonOpenTime,
        defaultCloseTime: _salonCloseTime,
        isDark: isDark,
      ),
    );
  }

  Future<void> _addBreak(String barberId) {
    return _showDialogAndRefresh(
      barberId: barberId,
      successMessage: 'Break added successfully',
      dialogBuilder: (isDark) => _AddBreakDialog(
        barberId: barberId,
        salonId: widget.salonId!,
        salonTimezone: _effectiveSalonTimezone,
        userTimezone: _userTimezone,
        existingBreaks: _groupedBreaks[barberId] ?? [],
        breakTypes: _breakTypes,
        defaultOpenTime: _salonOpenTime,
        defaultCloseTime: _salonCloseTime,
        isDark: isDark,
      ),
    );
  }

  Future<void> _editSchedule(Map<String, dynamic> schedule) {
    return _showDialogAndRefresh(
      barberId: schedule['barber_id'],
      successMessage: 'Schedule updated successfully',
      dialogBuilder: (isDark) => _EditScheduleDialog(
        schedule: schedule,
        salonTimezone: _effectiveSalonTimezone,
        userTimezone: _userTimezone,
        defaultOpenTime: _salonOpenTime,
        defaultCloseTime: _salonCloseTime,
        isDark: isDark,
      ),
    );
  }

  Future<void> _editBreak(Map<String, dynamic> breakItem) {
    // the other break types that already exist on this weekday
    final usedTypes = (_groupedBreaks[breakItem['barber_id']] ?? [])
        .where(
          (b) =>
              b['id'] != breakItem['id'] &&
              b['day_of_week'] == breakItem['day_of_week'],
        )
        .map((b) => (b['break_type'] ?? 'custom').toString())
        .toSet();

    return _showDialogAndRefresh(
      barberId: breakItem['barber_id'],
      successMessage: 'Break updated successfully',
      dialogBuilder: (isDark) => _EditBreakDialog(
        breakItem: breakItem,
        salonTimezone: _effectiveSalonTimezone,
        userTimezone: _userTimezone,
        breakTypes: _breakTypes,
        usedTypes: usedTypes,
        defaultOpenTime: _salonOpenTime,
        defaultCloseTime: _salonCloseTime,
        isDark: isDark,
      ),
    );
  }

  Future<void> _toggleWorkingStatus(Map<String, dynamic> schedule) async {
    final bool newStatus = !(schedule['is_working'] ?? true);

    // marking the day as OFF can leave bookings without a barber
    if (!newStatus) {
      final dow = (schedule['day_of_week'] as num).toInt();
      final ok = await _confirmImpact(
        context: context,
        supabase: supabase,
        isDark: _isDark,
        salonId: int.parse(widget.salonId!),
        barberId: schedule['barber_id'] as String,
        mode: 'window',
        dayOfWeek: dow,
        off: true,
        title: 'Mark ${_dayNames[dow] ?? 'this day'} as a day off?',
        confirmLabel: 'Day off anyway',
      );
      if (!ok || !mounted) return;
    }

    setState(() {
      final barberId = schedule['barber_id'] as String;
      if (_groupedSchedules.containsKey(barberId)) {
        final scheduleIndex = _groupedSchedules[barberId]!.indexWhere(
          (s) => s['id'] == schedule['id'],
        );
        if (scheduleIndex != -1) {
          _groupedSchedules[barberId]![scheduleIndex]['is_working'] = newStatus;
        }
      }

      final idx = _schedules.indexWhere((s) => s['id'] == schedule['id']);
      if (idx != -1) {
        _schedules[idx]['is_working'] = newStatus;
      }
    });
    _dataVersion.value++;

    try {
      await supabase
          .from('barber_schedules')
          .update({'is_working': newStatus})
          .eq('id', schedule['id']);

      if (mounted) {
        _showSnack(
          newStatus ? 'Working day enabled' : 'Working day disabled',
          newStatus ? Colors.green : Colors.orange,
          seconds: 1,
        );
      }
    } catch (e) {
      await _updateBarberData(schedule['barber_id']);
      if (mounted) {
        _showSnack('Could not update the day. Please try again.', Colors.red);
      }
    }
  }

  /// A weekday WITHOUT a schedule row = the barber works the full salon
  /// hours, so deleting a schedule never takes availability away.
  Future<void> _deleteSchedule(Map<String, dynamic> schedule) {
    return _deleteItem(
      table: 'barber_schedules',
      item: schedule,
      confirmTitle: 'Delete Schedule',
      confirmMessage:
          'Are you sure you want to delete this schedule?\n\nWithout a schedule the employee works the full business hours on this day.',
      doneMessage: 'Schedule deleted',
    );
  }

  /// Deleting a break only frees time.
  Future<void> _deleteBreak(Map<String, dynamic> breakItem) {
    return _deleteItem(
      table: 'barber_breaks',
      item: breakItem,
      confirmTitle: 'Delete Break',
      confirmMessage: 'Are you sure you want to delete this break?',
      doneMessage: 'Break deleted',
    );
  }

  // ==================== SPECIAL SCHEDULE CRUD ====================

  Future<void> _addSpecialSchedule(String barberId) {
    return _showDialogAndRefresh(
      barberId: barberId,
      successMessage: 'Special schedule added successfully',
      dialogBuilder: (isDark) => _AddSpecialScheduleDialog(
        barberId: barberId,
        salonId: widget.salonId!,
        salonTimezone: _effectiveSalonTimezone,
        userTimezone: _userTimezone,
        holidays: _holidays,
        defaultOpenTime: _salonOpenTime,
        defaultCloseTime: _salonCloseTime,
        isDark: isDark,
      ),
    );
  }

  Future<void> _addSpecialBreak(String barberId) {
    return _showDialogAndRefresh(
      barberId: barberId,
      successMessage: 'Special break added successfully',
      dialogBuilder: (isDark) => _AddSpecialBreakDialog(
        barberId: barberId,
        salonId: widget.salonId!,
        salonTimezone: _effectiveSalonTimezone,
        userTimezone: _userTimezone,
        holidays: _holidays,
        existingSpecialBreaks: _groupedSpecialBreaks[barberId] ?? [],
        breakTypes: _breakTypes,
        defaultOpenTime: _salonOpenTime,
        defaultCloseTime: _salonCloseTime,
        isDark: isDark,
      ),
    );
  }

  Future<void> _editSpecialSchedule(Map<String, dynamic> schedule) {
    return _showDialogAndRefresh(
      barberId: schedule['barber_id'],
      successMessage: 'Special schedule updated successfully',
      dialogBuilder: (isDark) => _EditSpecialScheduleDialog(
        schedule: schedule,
        salonTimezone: _effectiveSalonTimezone,
        userTimezone: _userTimezone,
        holidays: _holidays,
        defaultOpenTime: _salonOpenTime,
        defaultCloseTime: _salonCloseTime,
        isDark: isDark,
      ),
    );
  }

  Future<void> _editSpecialBreak(Map<String, dynamic> breakItem) {
    // the other break types that already exist on this date
    final usedTypes = (_groupedSpecialBreaks[breakItem['barber_id']] ?? [])
        .where(
          (b) =>
              b['id'] != breakItem['id'] &&
              b['break_date'] == breakItem['break_date'],
        )
        .map((b) => (b['break_type'] ?? 'custom').toString())
        .toSet();

    return _showDialogAndRefresh(
      barberId: breakItem['barber_id'],
      successMessage: 'Special break updated successfully',
      dialogBuilder: (isDark) => _EditSpecialBreakDialog(
        breakItem: breakItem,
        salonTimezone: _effectiveSalonTimezone,
        userTimezone: _userTimezone,
        holidays: _holidays,
        breakTypes: _breakTypes,
        usedTypes: usedTypes,
        defaultOpenTime: _salonOpenTime,
        defaultCloseTime: _salonCloseTime,
        isDark: isDark,
      ),
    );
  }

  /// Without the special schedule the normal weekly schedule applies again
  /// on that date (it can be a day off or shorter hours).
  Future<void> _deleteSpecialSchedule(Map<String, dynamic> schedule) {
    final date = DateTime.parse(schedule['schedule_date']);
    return _deleteItem(
      table: 'barber_special_schedules',
      item: schedule,
      confirmTitle: 'Delete Special Schedule',
      confirmMessage:
          'Delete special schedule for ${DateFormat('yyyy-MM-dd').format(date)}?\n\nThe normal weekly schedule applies again on that date.',
      doneMessage: 'Special schedule deleted',
      impactLoader: () => _loadImpacts(
        supabase: supabase,
        salonId: int.parse(widget.salonId!),
        barberId: schedule['barber_id'] as String,
        mode: 'revert_special_schedule',
        date: date,
      ),
    );
  }

  /// Without the special break the normal breaks of that weekday apply again.
  ///
  /// A row made from the weekly breaks (a "day copy": the barber started,
  /// skipped or moved a break on that day) is not a special break of its own:
  /// deleting it removes all the day copies of that date, so the weekly
  /// breaks apply again as a whole.
  Future<void> _deleteSpecialBreak(Map<String, dynamic> breakItem) {
    final date = DateTime.parse(breakItem['break_date']);
    final isCopy = breakItem['source_break_id'] != null;
    return _deleteItem(
      table: 'barber_special_breaks',
      item: breakItem,
      confirmTitle: isCopy
          ? 'Back to the normal breaks'
          : 'Delete Special Break',
      confirmMessage: isCopy
          ? 'On ${DateFormat('yyyy-MM-dd').format(date)} the employee changed, skipped or started a break. Remove these one-day changes?\n\nThe normal breaks of that weekday apply again on that date.'
          : 'Delete special break for ${DateFormat('yyyy-MM-dd').format(date)}?\n\nThe normal breaks of that weekday apply again on that date.',
      doneMessage: isCopy ? 'Normal breaks restored' : 'Special break deleted',
      deleter: !isCopy
          ? null
          : () async {
              await supabase
                  .from('barber_special_breaks')
                  .delete()
                  .eq('barber_id', breakItem['barber_id'])
                  .eq('salon_id', breakItem['salon_id'])
                  .eq('break_date', breakItem['break_date'])
                  .not('source_break_id', 'is', null);
            },
      impactLoader: () => _loadImpacts(
        supabase: supabase,
        salonId: int.parse(widget.salonId!),
        barberId: breakItem['barber_id'] as String,
        mode: 'revert_special_break',
        date: date,
      ),
    );
  }

  // ==================== BUILD METHODS ====================

  @override
  Widget build(BuildContext context) {
    final double padding = _isWeb ? 24.0 : 0.0;

    return Scaffold(
      backgroundColor: _isDark ? const Color(0xFF121212) : Colors.white,
      appBar: AppBar(
        title: const Text(
          'Employee Schedules',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
        backgroundColor: AppTheme.primary,
        foregroundColor: Colors.white,
        centerTitle: _isWeb,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.white),
          onPressed: () => Navigator.pop(context),
          tooltip: 'Back',
        ),
      ),
      body: _isLoading
          ? Center(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const CircularProgressIndicator(color: AppTheme.primary),
                    const SizedBox(height: 16),
                    Text(
                      'Loading schedules...',
                      style: TextStyle(
                        color: _isDark ? Colors.white60 : Colors.grey,
                      ),
                    ),
                  ],
                ),
              ),
            )
          : _loadError != null
          ? _buildErrorState(_loadError!)
          : _barbers.isEmpty
          ? _buildEmptyState(padding)
          : SafeArea(child: _isWeb ? _buildWebView() : _buildMobileView()),
    );
  }

  /// Shown when the salon settings / schedules could not be loaded: nothing
  /// is displayed or saved with a guessed timezone.
  Widget _buildErrorState(String message) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.cloud_off,
              size: 64,
              color: _isDark ? Colors.white30 : Colors.grey[400],
            ),
            const SizedBox(height: 16),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 15,
                color: _isDark ? Colors.white60 : Colors.grey[700],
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

  Widget _buildEmptyState(double padding) {
    final double pad = math.max(padding, 16);
    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          padding: EdgeInsets.all(pad),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: math.max(0, constraints.maxHeight - (pad * 2)),
            ),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.person_off,
                    size: _isWeb ? 80 : 64,
                    color: _isDark ? Colors.white30 : Colors.grey[400],
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'No employees found',
                    style: TextStyle(
                      fontSize: 18,
                      color: _isDark ? Colors.white60 : Colors.grey,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Add employees first to manage schedules',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: _isDark ? Colors.white70 : Colors.grey[600],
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
          ),
        );
      },
    );
  }

  // ============================================
  // ✅ USER TIMEZONE NOTE
  // The SALON timezone is not shown on this screen any more (it stays in the
  // add / edit dialogs). Only when the user is in ANOTHER timezone a note
  // explains the "Your time" reference lines; nothing is shown otherwise.
  // ============================================
  Widget _buildTimezoneInfoCard() {
    if (_isSameTimezone) return const SizedBox.shrink();

    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      color: _isDark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.orange.withValues(alpha: 0.3)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.person, size: 14, color: Colors.orange[700]),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'You are in: ${_getUserTimezoneDisplay()}',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: Colors.orange[700],
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Times shown are for business location',
                          style: TextStyle(
                            fontSize: 10,
                            fontStyle: FontStyle.italic,
                            color: _isDark ? Colors.white60 : Colors.grey[600],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (_salonOpenTime != null && _salonCloseTime != null) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.blue.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.blue.withValues(alpha: 0.2)),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.swap_horiz,
                      size: 14,
                      color: _isDark ? Colors.blue[300] : Colors.blue[700],
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Business hours: ${_formatTimeOfDay(_convertSalonTimeToUserTime(_salonOpenTime!))} - ${_formatTimeOfDay(_convertSalonTimeToUserTime(_salonCloseTime!))} (Your time)',
                        style: TextStyle(
                          fontSize: 10,
                          color: _isDark ? Colors.blue[300] : Colors.blue[700],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildWebView() {
    // Same structure as the Barber List screen: the scrollbar belongs to the
    // whole page (far-right edge of the screen); the content is centered.
    return LayoutBuilder(
      builder: (context, cons) {
        final screenW = cons.maxWidth;
        final contentW = screenW < _kMaxContentWidth
            ? screenW
            : _kMaxContentWidth;

        const side = 20.0;
        const gap = 16.0;
        const minTileWidth = 400.0;

        final inner = contentW - side * 2;
        final cols = ((inner + gap) / (minTileWidth + gap)).floor().clamp(1, 3);

        // rows of [cols] cards: same width (Expanded) and same height
        // (IntrinsicHeight + stretch). The last row keeps the card width.
        final rows = <Widget>[];
        for (var i = 0; i < _barbers.length; i += cols) {
          final slots = <Widget>[];
          for (var c = 0; c < cols; c++) {
            if (c > 0) slots.add(const SizedBox(width: gap));
            final idx = i + c;
            slots.add(
              Expanded(
                child: idx < _barbers.length
                    ? _buildBarberCard(_barbers[idx])
                    : const SizedBox.shrink(),
              ),
            );
          }
          rows.add(
            Padding(
              padding: const EdgeInsets.only(bottom: gap),
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: slots,
                ),
              ),
            ),
          );
        }

        final scroller = SingleChildScrollView(
          controller: _scrollController,
          physics: const AlwaysScrollableScrollPhysics(),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: _kMaxContentWidth),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(side, 12, side, 32),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildTimezoneInfoCard(),
                    _buildStatsRow(),
                    const SizedBox(height: 16),
                    ...rows,
                  ],
                ),
              ),
            ),
          ),
        );

        // scrollbar always visible, at the far-right edge of the screen
        return Scrollbar(
          controller: _scrollController,
          thumbVisibility: true,
          trackVisibility: true,
          thickness: 8.0,
          radius: const Radius.circular(10),
          scrollbarOrientation: ScrollbarOrientation.right,
          child: scroller,
        );
      },
    );
  }

  /// Stat tiles: one equal tile each, spread over the content width
  /// (same look as the Barber List screen).
  Widget _buildStatsRow() {
    final breaksCount = _groupedBreaks.values.expand((i) => i).length;
    final items = <List<dynamic>>[
      [Icons.people, 'Employees', _barbers.length, AppTheme.primary],
      [Icons.schedule, 'Schedules', _schedules.length, Colors.green],
      [Icons.free_breakfast, 'Breaks', breaksCount, Colors.orange],
      [
        Icons.event,
        'Special Schedules',
        _specialSchedules.length,
        Colors.purple,
      ],
      [Icons.event_busy, 'Special Breaks', _specialBreaks.length, Colors.teal],
    ];

    return Row(
      children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) const SizedBox(width: 12),
          Expanded(
            child: _buildStatCard(
              items[i][0] as IconData,
              items[i][1] as String,
              items[i][2] as int,
              items[i][3] as Color,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildStatCard(IconData icon, String label, int value, Color color) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _isDark ? const Color(0xFF1E1E1E) : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withValues(alpha: 0.2)),
        boxShadow: [
          BoxShadow(
            color: color.withValues(alpha: 0.08),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: color, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$value',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    color: color,
                  ),
                ),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: _isDark ? Colors.white60 : Colors.grey[600],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Mobile: one separate profile card per barber (like the Barber List).
  Widget _buildMobileView() {
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
      itemCount: _barbers.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) return _buildTimezoneInfoCard();
        return _buildMobileBarberCard(_barbers[index - 1]);
      },
    );
  }

  Widget _buildAvatar(
    Map<String, dynamic> barber, {
    required double radius,
    required double fontSize,
  }) {
    final avatar = barber['avatar'];
    final hasAvatar = avatar != null && avatar.toString().isNotEmpty;
    return CircleAvatar(
      radius: radius,
      backgroundColor: AppTheme.primary.withValues(alpha: 0.1),
      backgroundImage: hasAvatar ? NetworkImage(avatar.toString()) : null,
      child: !hasAvatar
          ? Text(
              _initialOf(barber['name']),
              style: TextStyle(
                color: AppTheme.primary,
                fontWeight: FontWeight.bold,
                fontSize: fontSize,
              ),
            )
          : null,
    );
  }

  /// Small coloured chip (same look as the chips of the Barber List tiles)
  Widget _infoChip(Color color, IconData icon, String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: _isDark ? 0.15 : 0.1),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: color, size: 12),
          const SizedBox(width: 4),
          Text(
            text,
            style: TextStyle(
              color: color,
              fontSize: 10,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  /// Avatar + name + email + count chips (profile part of a barber card).
  /// Used by the mobile tile and by the web card.
  Widget _buildBarberInfo(
    Map<String, dynamic> barber, {
    required double avatarRadius,
  }) {
    final id = barber['id'];
    final schedules = _groupedSchedules[id] ?? [];
    final breaks = _groupedBreaks[id] ?? [];
    final specialCount =
        (_groupedSpecialSchedules[id] ?? []).length +
        (_groupedSpecialBreaks[id] ?? []).length;
    final working = schedules.where((s) => s['is_working'] == true).length;
    final email = (barber['email'] ?? '').toString();

    return Row(
      children: [
        _buildAvatar(
          barber,
          radius: avatarRadius,
          fontSize: avatarRadius * 0.8,
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                barber['name'].toString(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 17,
                  color: _isDark ? Colors.white : Colors.black87,
                ),
              ),
              if (email.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  email,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    color: _isDark ? Colors.white60 : Colors.grey[600],
                  ),
                ),
              ],
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  _infoChip(
                    Colors.green,
                    Icons.check_circle,
                    '$working Working / ${schedules.length} Regular',
                  ),
                  _infoChip(
                    Colors.orange,
                    Icons.free_breakfast,
                    '${breaks.length} breaks',
                  ),
                  if (specialCount > 0)
                    _infoChip(
                      Colors.purple,
                      Icons.event,
                      '$specialCount special',
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// The four lists of a barber (special schedules, special breaks, regular
  /// schedules, regular breaks) - the same content as the mobile sheet.
  List<Widget> _buildScheduleSections(
    List<Map<String, dynamic>> schedules,
    List<Map<String, dynamic>> breaks,
    List<Map<String, dynamic>> specialSchedules,
    List<Map<String, dynamic>> specialBreaks,
  ) {
    return [
      if (specialSchedules.isNotEmpty) ...[
        _buildSectionHeader('🌟 Special Schedules', Colors.purple, Icons.event),
        const SizedBox(height: 8),
        ...specialSchedules.map(_buildSpecialScheduleItem),
        const SizedBox(height: 16),
      ],
      if (specialBreaks.isNotEmpty) ...[
        _buildSectionHeader('⏰ Special Breaks', Colors.teal, Icons.event_busy),
        const SizedBox(height: 8),
        ...specialBreaks.map(_buildSpecialBreakItem),
        const SizedBox(height: 16),
      ],
      if (schedules.isNotEmpty) ...[
        _buildSectionHeader(
          '📅 Regular Schedules',
          Colors.green,
          Icons.schedule,
        ),
        const SizedBox(height: 8),
        ...schedules.map(_buildScheduleItem),
        const SizedBox(height: 16),
      ],
      if (breaks.isNotEmpty) ...[
        _buildSectionHeader(
          '☕ Regular Breaks',
          Colors.orange,
          Icons.free_breakfast,
        ),
        const SizedBox(height: 8),
        ...breaks.map(_buildBreakItem),
      ],
    ];
  }

  /// Web: the COMPLETE barber card (profile, add buttons and all lists).
  /// The card grows with its content - the page itself scrolls.
  Widget _buildBarberCard(Map<String, dynamic> barber) {
    final id = barber['id'];
    final schedules = _groupedSchedules[id] ?? [];
    final breaks = _groupedBreaks[id] ?? [];
    final specialSchedules = _groupedSpecialSchedules[id] ?? [];
    final specialBreaks = _groupedSpecialBreaks[id] ?? [];
    final bool isEmpty =
        schedules.isEmpty &&
        breaks.isEmpty &&
        specialSchedules.isEmpty &&
        specialBreaks.isEmpty;

    return Card(
      margin: EdgeInsets.zero,
      color: _isDark ? const Color(0xFF1E1E1E) : Colors.white,
      elevation: 2,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: _isDark ? Colors.white12 : Colors.grey[300]!),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildBarberInfo(barber, avatarRadius: 28),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _buildActionChip(
                  'Special Break',
                  Icons.event_busy,
                  Colors.teal,
                  () => _addSpecialBreak(barber['id']),
                  _isDark,
                ),
                _buildActionChip(
                  'Special Schedule',
                  Icons.event,
                  Colors.purple,
                  () => _addSpecialSchedule(barber['id']),
                  _isDark,
                ),
                _buildActionChip(
                  'Break',
                  Icons.free_breakfast,
                  Colors.orange,
                  () => _addBreak(barber['id']),
                  _isDark,
                ),
                _buildActionChip(
                  'Schedule',
                  Icons.add,
                  Colors.green,
                  () => _addSchedule(barber['id']),
                  _isDark,
                ),
              ],
            ),
            Divider(
              height: 28,
              color: _isDark ? Colors.white12 : Colors.grey[200],
            ),
            if (isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Center(
                  child: Text(
                    'No schedules yet',
                    style: TextStyle(
                      fontSize: 12,
                      color: _isDark ? Colors.white54 : Colors.grey,
                    ),
                  ),
                ),
              )
            else
              ..._buildScheduleSections(
                schedules,
                breaks,
                specialSchedules,
                specialBreaks,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildSectionHeader(String title, Color color, IconData icon) {
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 4),
      child: Row(
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 4),
          Text(
            title,
            style: TextStyle(
              fontWeight: FontWeight.bold,
              fontSize: 12,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  Widget _smallIconButton(
    IconData icon,
    double size,
    Color color,
    VoidCallback onPressed,
  ) {
    return IconButton(
      icon: Icon(icon, size: size, color: color),
      onPressed: onPressed,
      padding: const EdgeInsets.all(4),
      constraints: const BoxConstraints(),
    );
  }

  /// "Salon holiday - not applied" tag for a special row on a holiday date
  Widget _breakTag(String text, Color color) {
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Text(
        text,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 9,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }

  Widget _holidayTag(String holidayName) {
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Text(
        '🚫 Business holiday ($holidayName) - not applied',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 9,
          fontWeight: FontWeight.w600,
          color: _isDark ? Colors.orange[300] : Colors.orange[800],
        ),
      ),
    );
  }

  // ============================================
  // ✅ SPECIAL SCHEDULE ITEM
  // ============================================
  Widget _buildSpecialScheduleItem(Map<String, dynamic> schedule) {
    final date = DateTime.parse(schedule['schedule_date']);
    final startTime = _formatTime(schedule['start_time']);
    final endTime = _formatTime(schedule['end_time']);
    final isWorking = schedule['is_working'] ?? true;
    final reason = schedule['reason'] ?? 'Special day';
    final holidayName = _holidays[_dateOnly(date)];

    final userStartTime = _formatUtcToUserTime(schedule['start_time']);
    final userEndTime = _formatUtcToUserTime(schedule['end_time']);

    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.purple.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: holidayName != null
              ? Colors.orange.withValues(alpha: 0.5)
              : Colors.purple.withValues(alpha: 0.3),
          width: 0.5,
        ),
      ),
      child: Row(
        children: [
          Expanded(
            flex: 2,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  DateFormat('MMM dd, yyyy').format(date),
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 11,
                    color: _isDark ? Colors.white : Colors.black87,
                  ),
                ),
                Text(
                  reason,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 9, color: Colors.purple[600]),
                ),
                if (holidayName != null) _holidayTag(holidayName),
              ],
            ),
          ),
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$startTime - $endTime',
                  style: TextStyle(
                    fontSize: 11,
                    color: _isDark ? Colors.white70 : Colors.black87,
                  ),
                ),
                if (userStartTime.isNotEmpty && userEndTime.isNotEmpty)
                  Text(
                    'Your time: $userStartTime - $userEndTime',
                    style: TextStyle(
                      fontSize: 9,
                      fontStyle: FontStyle.italic,
                      color: _isDark ? Colors.blue[300] : Colors.blue[700],
                    ),
                  ),
              ],
            ),
          ),
          if (!isWorking)
            Container(
              margin: const EdgeInsets.only(right: 4),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.red,
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Text(
                'Off',
                style: TextStyle(color: Colors.white, fontSize: 9),
              ),
            ),
          _smallIconButton(
            Icons.edit,
            14,
            _isDark ? Colors.white60 : Colors.grey,
            () => _editSpecialSchedule(schedule),
          ),
          _smallIconButton(
            Icons.delete,
            14,
            Colors.red,
            () => _deleteSpecialSchedule(schedule),
          ),
        ],
      ),
    );
  }

  // ============================================
  // ✅ SPECIAL BREAK ITEM
  // ============================================
  Widget _buildSpecialBreakItem(Map<String, dynamic> breakItem) {
    final date = DateTime.parse(breakItem['break_date']);
    final startTime = _formatTime(breakItem['start_time']);
    final endTime = _formatTime(breakItem['end_time']);
    final breakType = breakItem['break_type'] ?? 'custom';
    final breakTypeData = _breakTypes.firstWhere(
      (b) => b['id'] == breakType,
      orElse: () => _breakTypes.last,
    );
    final holidayName = _holidays[_dateOnly(date)];

    final userStartTime = _formatUtcToUserTime(breakItem['start_time']);
    final userEndTime = _formatUtcToUserTime(breakItem['end_time']);

    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.teal.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: holidayName != null
              ? Colors.orange.withValues(alpha: 0.5)
              : Colors.teal.withValues(alpha: 0.3),
          width: 0.5,
        ),
      ),
      child: Row(
        children: [
          Expanded(
            flex: 2,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  DateFormat('MMM dd, yyyy').format(date),
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 11,
                    color: _isDark ? Colors.white : Colors.black87,
                  ),
                ),
                Text(
                  breakTypeData['name'],
                  style: TextStyle(fontSize: 9, color: Colors.teal[600]),
                ),
                if (holidayName != null) _holidayTag(holidayName),
                if (breakItem['is_skipped'] == true)
                  _breakTag('Skipped on this day', Colors.grey)
                else if (breakItem['source_break_id'] != null)
                  _breakTag(
                    breakItem['is_fixed'] == true
                        ? 'Day copy • time set on the day'
                        : 'Day copy of the weekly break',
                    Colors.blueGrey,
                  ),
              ],
            ),
          ),
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$startTime - $endTime',
                  style: TextStyle(
                    fontSize: 11,
                    color: _isDark ? Colors.white70 : Colors.black87,
                  ),
                ),
                if (userStartTime.isNotEmpty && userEndTime.isNotEmpty)
                  Text(
                    'Your time: $userStartTime - $userEndTime',
                    style: TextStyle(
                      fontSize: 9,
                      fontStyle: FontStyle.italic,
                      color: _isDark ? Colors.blue[300] : Colors.blue[700],
                    ),
                  ),
              ],
            ),
          ),
          _smallIconButton(
            Icons.edit,
            14,
            _isDark ? Colors.white60 : Colors.grey,
            () => _editSpecialBreak(breakItem),
          ),
          _smallIconButton(
            Icons.delete,
            14,
            Colors.red,
            () => _deleteSpecialBreak(breakItem),
          ),
        ],
      ),
    );
  }

  // ============================================
  // ✅ SCHEDULE ITEM
  // ============================================
  Widget _buildScheduleItem(Map<String, dynamic> schedule) {
    final dayName = _dayNames[schedule['day_of_week']] ?? 'Unknown';
    final startTime = _formatTime(schedule['start_time']);
    final endTime = _formatTime(schedule['end_time']);
    final isWorking = schedule['is_working'] ?? true;
    final isMobile = _isMobile;

    final userStartTime = _formatUtcToUserTime(schedule['start_time']);
    final userEndTime = _formatUtcToUserTime(schedule['end_time']);
    final hasUserTime = userStartTime.isNotEmpty && userEndTime.isNotEmpty;

    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: isWorking
            ? Colors.green.withValues(alpha: 0.05)
            : Colors.red.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: isWorking
              ? Colors.green.withValues(alpha: 0.3)
              : Colors.red.withValues(alpha: 0.3),
          width: 0.5,
        ),
      ),
      child: Row(
        children: [
          Expanded(
            flex: isMobile ? 3 : 2,
            child: Row(
              children: [
                Icon(
                  isWorking ? Icons.check_circle : Icons.cancel,
                  size: isMobile ? 12 : 14,
                  color: isWorking ? Colors.green : Colors.red,
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    isMobile && dayName.length >= 3
                        ? dayName.substring(0, 3)
                        : dayName,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: isMobile ? 11 : 12,
                      color: isWorking
                          ? (_isDark ? Colors.white : Colors.black87)
                          : (_isDark ? Colors.white70 : Colors.grey[600]),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            flex: isMobile ? 4 : 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$startTime - $endTime',
                  style: TextStyle(
                    fontSize: isMobile ? 10 : 11,
                    color: isWorking
                        ? (_isDark ? Colors.white70 : Colors.grey[700])
                        : (_isDark ? Colors.white70 : Colors.grey[500]),
                    decoration: isWorking ? null : TextDecoration.lineThrough,
                  ),
                ),
                if (hasUserTime && isWorking)
                  Text(
                    'Your time: $userStartTime - $userEndTime',
                    style: TextStyle(
                      fontSize: isMobile ? 9 : 10,
                      fontStyle: FontStyle.italic,
                      color: _isDark ? Colors.blue[300] : Colors.blue[700],
                    ),
                  ),
              ],
            ),
          ),
          SizedBox(
            width: isMobile ? 35 : 40,
            height: isMobile ? 25 : 30,
            child: Transform.scale(
              scale: isMobile ? 0.6 : 0.7,
              child: Switch(
                value: isWorking,
                onChanged: (_) => _toggleWorkingStatus(schedule),
                activeThumbColor: Colors.green,
                inactiveThumbColor: Colors.red,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ),
          _smallIconButton(
            Icons.edit,
            isMobile ? 16 : 18,
            _isDark ? Colors.white60 : Colors.grey,
            () => _editSchedule(schedule),
          ),
          _smallIconButton(
            Icons.delete,
            isMobile ? 16 : 18,
            Colors.red,
            () => _deleteSchedule(schedule),
          ),
        ],
      ),
    );
  }

  // ============================================
  // ✅ BREAK ITEM
  // ============================================
  Widget _buildBreakItem(Map<String, dynamic> breakItem) {
    final dayName = _dayNames[breakItem['day_of_week']] ?? 'Unknown';
    final startTime = _formatTime(breakItem['start_time']);
    final endTime = _formatTime(breakItem['end_time']);
    final breakType = breakItem['break_type'] ?? 'custom';
    final breakTypeData = _breakTypes.firstWhere(
      (b) => b['id'] == breakType,
      orElse: () => _breakTypes.last,
    );
    final isMobile = _isMobile;

    final userStartTime = _formatUtcToUserTime(breakItem['start_time']);
    final userEndTime = _formatUtcToUserTime(breakItem['end_time']);
    final hasUserTime = userStartTime.isNotEmpty && userEndTime.isNotEmpty;

    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.orange.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: Colors.orange.withValues(alpha: 0.3),
          width: 0.5,
        ),
      ),
      child: Row(
        children: [
          Expanded(
            flex: isMobile ? 3 : 2,
            child: Row(
              children: [
                Icon(
                  breakTypeData['icon'],
                  size: isMobile ? 12 : 14,
                  color: Colors.orange,
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    isMobile && dayName.length >= 3
                        ? dayName.substring(0, 3)
                        : dayName,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: isMobile ? 11 : 12,
                      color: _isDark ? Colors.white : Colors.black87,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            flex: isMobile ? 4 : 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$startTime - $endTime',
                  style: TextStyle(
                    fontSize: isMobile ? 10 : 11,
                    color: _isDark
                        ? Colors.white70
                        : (isMobile ? Colors.grey[600] : Colors.grey),
                  ),
                ),
                Text(
                  breakTypeData['name'],
                  style: TextStyle(
                    fontSize: isMobile ? 9 : 10,
                    color: Colors.orange,
                  ),
                ),
                if (hasUserTime)
                  Text(
                    'Your time: $userStartTime - $userEndTime',
                    style: TextStyle(
                      fontSize: isMobile ? 9 : 10,
                      fontStyle: FontStyle.italic,
                      color: _isDark ? Colors.blue[300] : Colors.blue[700],
                    ),
                  ),
              ],
            ),
          ),
          _smallIconButton(
            Icons.edit,
            isMobile ? 16 : 18,
            _isDark ? Colors.white60 : Colors.grey,
            () => _editBreak(breakItem),
          ),
          _smallIconButton(
            Icons.delete,
            isMobile ? 16 : 18,
            Colors.red,
            () => _deleteBreak(breakItem),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileBarberCard(Map<String, dynamic> barber) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      color: _isDark ? const Color(0xFF1E1E1E) : Colors.white,
      elevation: 2,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: _isDark ? Colors.white12 : Colors.grey[300]!),
      ),
      child: InkWell(
        onTap: () => _showBarberScheduleDialog(barber),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: _buildBarberInfo(barber, avatarRadius: 28),
            ),
            Divider(
              height: 1,
              color: _isDark ? Colors.white12 : Colors.grey[200],
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  _buildActionChip(
                    'View Schedule',
                    Icons.schedule,
                    AppTheme.primary,
                    () => _showBarberScheduleDialog(barber),
                    _isDark,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showBarberScheduleDialog(Map<String, dynamic> barber) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => DraggableScrollableSheet(
        initialChildSize: 0.9,
        minChildSize: 0.5,
        maxChildSize: 0.95,
        expand: false,
        builder: (sheetInnerContext, scrollController) {
          return ValueListenableBuilder<int>(
            valueListenable: _dataVersion,
            builder: (valueContext, version, child) {
              // ✅ Use sheet's own context for theme (avoids stale outer state)
              final isDark = valueContext.isDarkMode;

              final schedules = _groupedSchedules[barber['id']] ?? [];
              final breaks = _groupedBreaks[barber['id']] ?? [];
              final specialSchedules =
                  _groupedSpecialSchedules[barber['id']] ?? [];
              final specialBreaks = _groupedSpecialBreaks[barber['id']] ?? [];

              return Container(
                decoration: BoxDecoration(
                  color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(20),
                  ),
                ),
                child: Column(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(
                            color: isDark ? Colors.white12 : Colors.grey[200]!,
                            width: 0.5,
                          ),
                        ),
                      ),
                      child: Row(
                        children: [
                          _buildAvatar(barber, radius: 20, fontSize: 16),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  barber['name'],
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 16,
                                    color: isDark
                                        ? Colors.white
                                        : Colors.black87,
                                  ),
                                ),
                                Text(
                                  '${schedules.where((s) => s['is_working'] == true).length} Working / ${schedules.length} Regular',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: isDark
                                        ? Colors.white60
                                        : Colors.grey[600],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            icon: Icon(
                              Icons.close,
                              color: isDark ? Colors.white : Colors.grey,
                            ),
                            onPressed: () => Navigator.pop(sheetInnerContext),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        controller: scrollController,
                        padding: const EdgeInsets.all(16),
                        children: [
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              _buildActionChip(
                                'Special Break',
                                Icons.event_busy,
                                Colors.teal,
                                () => _addSpecialBreak(barber['id']),
                                isDark,
                              ),
                              _buildActionChip(
                                'Special Schedule',
                                Icons.event,
                                Colors.purple,
                                () => _addSpecialSchedule(barber['id']),
                                isDark,
                              ),
                              _buildActionChip(
                                'Break',
                                Icons.free_breakfast,
                                Colors.orange,
                                () => _addBreak(barber['id']),
                                isDark,
                              ),
                              _buildActionChip(
                                'Schedule',
                                Icons.add,
                                Colors.green,
                                () => _addSchedule(barber['id']),
                                isDark,
                              ),
                            ],
                          ),
                          const SizedBox(height: 20),
                          if (specialSchedules.isNotEmpty) ...[
                            _buildSectionHeader(
                              '🌟 Special Schedules',
                              Colors.purple,
                              Icons.event,
                            ),
                            const SizedBox(height: 8),
                            ...specialSchedules.map(
                              (ss) => _buildSpecialScheduleItem(ss),
                            ),
                            const SizedBox(height: 16),
                          ],
                          if (specialBreaks.isNotEmpty) ...[
                            _buildSectionHeader(
                              '⏰ Special Breaks',
                              Colors.teal,
                              Icons.event_busy,
                            ),
                            const SizedBox(height: 8),
                            ...specialBreaks.map(
                              (sb) => _buildSpecialBreakItem(sb),
                            ),
                            const SizedBox(height: 16),
                          ],
                          if (schedules.isNotEmpty) ...[
                            _buildSectionHeader(
                              '📅 Regular Schedules',
                              Colors.green,
                              Icons.schedule,
                            ),
                            const SizedBox(height: 8),
                            ...schedules.map(
                              (schedule) => _buildScheduleItem(schedule),
                            ),
                            const SizedBox(height: 16),
                          ],
                          if (breaks.isNotEmpty) ...[
                            _buildSectionHeader(
                              '☕ Regular Breaks',
                              Colors.orange,
                              Icons.free_breakfast,
                            ),
                            const SizedBox(height: 8),
                            ...breaks.map(
                              (breakItem) => _buildBreakItem(breakItem),
                            ),
                          ],
                          if (schedules.isEmpty &&
                              breaks.isEmpty &&
                              specialSchedules.isEmpty &&
                              specialBreaks.isEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 24),
                              child: Center(
                                child: Text(
                                  'No schedules yet',
                                  style: TextStyle(
                                    color: isDark
                                        ? Colors.white54
                                        : Colors.grey,
                                  ),
                                ),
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
        },
      ),
    );
  }

  Widget _buildActionChip(
    String label,
    IconData icon,
    Color color,
    VoidCallback onPressed,
    bool isDark,
  ) {
    return ActionChip(
      avatar: Icon(icon, size: 18, color: color),
      label: Text(
        label,
        style: TextStyle(color: isDark ? Colors.white : Colors.black87),
      ),
      onPressed: onPressed,
      backgroundColor: color.withValues(alpha: 0.1),
      side: BorderSide(color: color.withValues(alpha: 0.3)),
    );
  }
}

// ============================================
// ✅ SHARED DIALOG WIDGETS (dark mode + responsive)
// ============================================

class _DialogShell extends StatelessWidget {
  final bool isDark;
  final String title;
  final List<Widget> children;
  // ✅ NEW: optional timezone hint (shown under title)
  final String? timezoneHint;

  const _DialogShell({
    required this.isDark,
    required this.title,
    required this.children,
    this.timezoneHint,
  });

  @override
  Widget build(BuildContext context) {
    final bool isWeb = context.isWeb;
    final size = MediaQuery.sizeOf(context);

    return Dialog(
      backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 24),
      child: Container(
        width: isWeb ? 500 : size.width * 0.92,
        constraints: BoxConstraints(maxHeight: size.height * 0.8),
        padding: EdgeInsets.all(isWeb ? 24 : 16),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: isWeb ? 20 : 18,
                  fontWeight: FontWeight.bold,
                  color: isDark ? Colors.white : Colors.black87,
                ),
              ),
              if (timezoneHint != null) ...[
                const SizedBox(height: 4),
                Row(
                  children: [
                    Icon(
                      Icons.public,
                      size: 12,
                      color: isDark ? Colors.white60 : Colors.grey[600],
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        timezoneHint!,
                        style: TextStyle(
                          fontSize: 11,
                          fontStyle: FontStyle.italic,
                          color: isDark ? Colors.white60 : Colors.grey[600],
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 20),
              ...children,
            ],
          ),
        ),
      ),
    );
  }
}

class _DialogLabel extends StatelessWidget {
  final String text;
  final bool isDark;

  const _DialogLabel(this.text, {required this.isDark});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        text,
        style: TextStyle(
          fontWeight: FontWeight.bold,
          color: isDark ? Colors.white : Colors.black87,
        ),
      ),
    );
  }
}

class _TimeRangeRow extends StatelessWidget {
  final TimeOfDay? startTime;
  final TimeOfDay? endTime;
  final ValueChanged<TimeOfDay> onStartSelected;
  final ValueChanged<TimeOfDay> onEndSelected;
  final bool isDark;

  const _TimeRangeRow({
    required this.startTime,
    required this.endTime,
    required this.onStartSelected,
    required this.onEndSelected,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    final startField = _TimePickerField(
      label: 'Start Time',
      initialTime: startTime,
      onTimeSelected: onStartSelected,
      isDark: isDark,
    );
    final endField = _TimePickerField(
      label: 'End Time',
      initialTime: endTime,
      onTimeSelected: onEndSelected,
      isDark: isDark,
    );

    if (!context.isWeb) {
      return Column(
        children: [startField, const SizedBox(height: 12), endField],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: startField),
        const SizedBox(width: 12),
        Expanded(child: endField),
      ],
    );
  }
}

/// "Your time: ..." reference line (same hours on the user's clock).
/// Shows nothing when the user is in the salon's timezone.
class _UserTimeReference extends StatelessWidget {
  final TimeOfDay start;
  final TimeOfDay end;
  final String salonTimezone;
  final String userTimezone;
  final bool isDark;

  const _UserTimeReference({
    required this.start,
    required this.end,
    required this.salonTimezone,
    required this.userTimezone,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    if (salonTimezone.isEmpty ||
        userTimezone.isEmpty ||
        salonTimezone == userTimezone) {
      return const SizedBox.shrink();
    }

    final String text;
    try {
      final s = TimezoneService.convertTimeOfDayBetweenTimezones(
        start,
        fromTimezone: salonTimezone,
        toTimezone: userTimezone,
      );
      final e = TimezoneService.convertTimeOfDayBetweenTimezones(
        end,
        fromTimezone: salonTimezone,
        toTimezone: userTimezone,
      );
      text = 'Your time: ${_formatTod(s)} - ${_formatTod(e)}';
    } catch (_) {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: Colors.blue.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            Icon(
              Icons.swap_horiz,
              size: 14,
              color: isDark ? Colors.blue[300] : Colors.blue[700],
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                text,
                style: TextStyle(
                  fontSize: 11,
                  fontStyle: FontStyle.italic,
                  color: isDark ? Colors.blue[300] : Colors.blue[700],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Warns when a working window is (partly) outside the salon hours.
/// The database cuts every barber window to the salon's open / close time
/// of THAT date, so only the part inside the salon hours can be booked.
class _SalonHoursNote extends StatelessWidget {
  final TimeOfDay start;
  final TimeOfDay end;
  final TimeOfDay? salonOpen;
  final TimeOfDay? salonClose;
  final bool isDark;

  const _SalonHoursNote({
    required this.start,
    required this.end,
    required this.salonOpen,
    required this.salonClose,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    if (salonOpen == null || salonClose == null) {
      return const SizedBox.shrink();
    }

    final s = _minOfDay(start);
    final e = _minOfDay(end, isEnd: true);
    final o = _minOfDay(salonOpen!);
    final c = _minOfDay(salonClose!, isEnd: true);

    if (e <= s) {
      return const SizedBox.shrink(); // invalid range: handled on save
    }
    if (s >= o && e <= c) return const SizedBox.shrink(); // inside: fine

    final bool completelyOutside = e <= o || s >= c;
    final hours = '${_formatTod(salonOpen!)} - ${_formatTod(salonClose!)}';
    final message = completelyOutside
        ? 'This time is completely outside the business hours ($hours). Nothing can be booked in it.'
        : 'Business hours are $hours. Only the part inside the business hours can be booked.';

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: Colors.orange.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Colors.orange.withValues(alpha: 0.35)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.info_outline,
              size: 14,
              color: isDark ? Colors.orange[300] : Colors.orange[800],
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                style: TextStyle(
                  fontSize: 11,
                  color: isDark ? Colors.orange[300] : Colors.orange[800],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The salon has SPECIAL hours (or a holiday) on the picked date.
class _SalonDayNote extends StatelessWidget {
  final _SalonDayInfo? info;
  final bool isDark;

  const _SalonDayNote({required this.info, required this.isDark});

  @override
  Widget build(BuildContext context) {
    final i = info;
    if (i == null) return const SizedBox.shrink();

    final String message;
    final Color color;
    if (i.isHoliday) {
      message =
          'The business is closed on this date${(i.reason ?? '').isNotEmpty ? ' (${i.reason})' : ''}. This will not be applied.';
      color = Colors.red;
    } else if (i.hasSpecial && i.open != null && i.close != null) {
      message =
          'The business has special hours on this date: ${_formatTod(i.open!)} - ${_formatTod(i.close!)}${(i.reason ?? '').isNotEmpty ? ' (${i.reason})' : ''}.';
      color = Colors.blue;
    } else {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              i.isHoliday ? Icons.event_busy : Icons.access_time,
              size: 14,
              color: isDark ? color.withValues(alpha: 0.9) : color,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                style: TextStyle(
                  fontSize: 11,
                  color: isDark ? color.withValues(alpha: 0.9) : color,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Red note for a special row whose date is a salon holiday.
class _HolidayNote extends StatelessWidget {
  final String? holidayName;
  final bool isDark;

  const _HolidayNote({required this.holidayName, required this.isDark});

  @override
  Widget build(BuildContext context) {
    if (holidayName == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: Colors.red.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Colors.red.withValues(alpha: 0.3)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.event_busy,
              size: 14,
              color: isDark ? Colors.red[300] : Colors.red[700],
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'This date is a business holiday ($holidayName). The business is closed, so this is not applied.',
                style: TextStyle(
                  fontSize: 11,
                  color: isDark ? Colors.red[300] : Colors.red[700],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WorkingSwitchCard extends StatelessWidget {
  final bool isWorking;
  final ValueChanged<bool> onChanged;
  final bool isDark;
  final String title;
  final String? subtitle;

  const _WorkingSwitchCard({
    required this.isWorking,
    required this.onChanged,
    required this.isDark,
    required this.title,
    this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: isWorking
            ? Colors.green.withValues(alpha: 0.1)
            : Colors.red.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isWorking
              ? Colors.green.withValues(alpha: 0.3)
              : Colors.red.withValues(alpha: 0.3),
        ),
      ),
      child: Row(
        children: [
          Icon(
            isWorking ? Icons.check_circle : Icons.cancel,
            color: isWorking ? Colors.green : Colors.red,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: isWorking ? Colors.green : Colors.red,
                  ),
                ),
                if (subtitle != null)
                  Text(
                    subtitle!,
                    style: TextStyle(
                      fontSize: 12,
                      color: isDark ? Colors.white60 : Colors.grey[600],
                    ),
                  ),
              ],
            ),
          ),
          Switch(
            value: isWorking,
            onChanged: onChanged,
            activeThumbColor: Colors.green,
            inactiveThumbColor: Colors.red,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ],
      ),
    );
  }
}

class _DialogActions extends StatelessWidget {
  final bool isDark;
  final String confirmLabel;
  final VoidCallback? onConfirm;
  final bool isLoading;

  const _DialogActions({
    required this.isDark,
    required this.confirmLabel,
    required this.onConfirm,
    required this.isLoading,
  });

  @override
  Widget build(BuildContext context) {
    final bool isMobile = !context.isWeb;

    final cancelButton = TextButton(
      onPressed: () => Navigator.pop(context),
      style: TextButton.styleFrom(
        padding: isMobile ? const EdgeInsets.symmetric(vertical: 12) : null,
        foregroundColor: isDark ? Colors.white60 : Colors.black87,
      ),
      child: const Text('Cancel'),
    );

    final confirmButton = ElevatedButton(
      onPressed: onConfirm,
      style: ElevatedButton.styleFrom(
        backgroundColor: AppTheme.primary,
        foregroundColor: Colors.white,
        padding: isMobile ? const EdgeInsets.symmetric(vertical: 12) : null,
      ),
      child: isLoading
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Colors.white,
              ),
            )
          : Text(confirmLabel),
    );

    if (isMobile) {
      return Column(
        children: [
          SizedBox(width: double.infinity, child: cancelButton),
          const SizedBox(height: 8),
          SizedBox(width: double.infinity, child: confirmButton),
        ],
      );
    }

    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [cancelButton, const SizedBox(width: 12), confirmButton],
    );
  }
}

/// Date field. The dates are plain SALON-local dates, and "today" is the
/// SALON's today (not the phone's: they differ across timezones).
/// Salon holidays are greyed out: the salon is closed, so a special schedule
/// / special break there would never be applied.
class _DateField extends StatelessWidget {
  final DateTime? date;
  final ValueChanged<DateTime> onPicked;
  final bool isDark;
  final String salonTimezone;
  final Map<DateTime, String>? holidays;

  const _DateField({
    required this.date,
    required this.onPicked,
    required this.isDark,
    required this.salonTimezone,
    this.holidays,
  });

  DateTime _salonToday() {
    try {
      final n = TimezoneService.getNowInTimezone(salonTimezone);
      return DateTime(n.year, n.month, n.day);
    } catch (_) {
      final n = DateTime.now();
      return DateTime(n.year, n.month, n.day);
    }
  }

  bool _isHoliday(DateTime d) =>
      holidays != null && holidays!.containsKey(_dateOnly(d));

  @override
  Widget build(BuildContext context) {
    final bool isMobile = !context.isWeb;

    return GestureDetector(
      onTap: () async {
        final today = _salonToday();
        // date-only arithmetic (not Duration: DST days are 23 / 25 hours)
        final last = DateTime(today.year, today.month, today.day + 365);

        // the initial date must be selectable (not a holiday)
        var initial = (date != null && !date!.isBefore(today)) ? date! : today;
        while (!initial.isAfter(last) && _isHoliday(initial)) {
          initial = DateTime(initial.year, initial.month, initial.day + 1);
        }
        if (initial.isAfter(last)) initial = today;

        final picked = await showDatePicker(
          context: context,
          initialDate: initial,
          firstDate: today,
          lastDate: last,
          selectableDayPredicate: (d) => !_isHoliday(d),
          helpText: (holidays != null && holidays!.isNotEmpty)
              ? 'Select date (business holidays are greyed out)'
              : null,
        );
        if (picked != null) onPicked(picked);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          border: Border.all(
            color: isDark ? Colors.grey[700]! : Colors.grey[300]!,
          ),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Icon(
              Icons.calendar_today,
              color: date != null
                  ? AppTheme.primary
                  : (isDark ? Colors.white70 : Colors.grey),
              size: isMobile ? 20 : 24,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                date != null
                    ? DateFormat('yyyy-MM-dd').format(date!)
                    : 'Select date',
                style: TextStyle(
                  color: isDark ? Colors.white : Colors.black87,
                  fontSize: isMobile ? 14 : 16,
                ),
              ),
            ),
            Icon(
              Icons.arrow_drop_down,
              color: isDark ? Colors.white70 : Colors.grey,
              size: isMobile ? 20 : 24,
            ),
          ],
        ),
      ),
    );
  }
}

class _DayChips extends StatelessWidget {
  final int? selectedDay;
  final List<int> availableDays;
  final ValueChanged<int> onSelected;
  final bool isDark;

  const _DayChips({
    required this.selectedDay,
    required this.availableDays,
    required this.onSelected,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: _kDays.map((day) {
        final isSelected = selectedDay == day['id'];
        final isAvailable = availableDays.contains(day['id']);
        return FilterChip(
          label: Text(
            day['name'],
            style: TextStyle(
              color: isSelected
                  ? AppTheme.primary
                  : (isDark ? Colors.white70 : Colors.black87),
            ),
          ),
          selected: isSelected,
          onSelected: isAvailable
              ? (selected) => onSelected(day['id'] as int)
              : null,
          backgroundColor: isDark ? const Color(0xFF2A2A2A) : Colors.grey[100],
          selectedColor: AppTheme.primary.withValues(alpha: 0.2),
          checkmarkColor: AppTheme.primary,
          avatar: isAvailable
              ? null
              : Icon(
                  Icons.lock,
                  size: 16,
                  color: isDark ? Colors.white30 : Colors.grey,
                ),
        );
      }).toList(),
    );
  }
}

/// Break type chips. [disabledTypes] = types that already exist on the same
/// day / date (a barber can have one break of each type per day).
class _BreakTypeChips extends StatelessWidget {
  final List<Map<String, dynamic>> types;
  final String selected;
  final ValueChanged<String> onSelected;
  final bool isDark;
  final Set<String> disabledTypes;

  const _BreakTypeChips({
    required this.types,
    required this.selected,
    required this.onSelected,
    required this.isDark,
    this.disabledTypes = const {},
  });

  @override
  Widget build(BuildContext context) {
    final bool isMobile = !context.isWeb;

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      alignment: WrapAlignment.start,
      children: types.map((type) {
        final isSelected = selected == type['id'];
        final bool disabled = disabledTypes.contains(type['id']) && !isSelected;
        return FilterChip(
          label: Text(
            type['name'],
            style: TextStyle(
              fontSize: isMobile ? 11 : 13,
              color: isSelected
                  ? AppTheme.primary
                  : (isDark ? Colors.white70 : Colors.black87),
            ),
          ),
          selected: isSelected,
          onSelected: disabled
              ? null
              : (value) {
                  if (value) onSelected(type['id'] as String);
                },
          avatar: disabled
              ? Icon(
                  Icons.lock,
                  size: isMobile ? 16 : 18,
                  color: isDark ? Colors.white30 : Colors.grey,
                )
              : Icon(
                  type['icon'],
                  size: isMobile ? 16 : 18,
                  color: isSelected ? AppTheme.primary : Colors.grey,
                ),
          backgroundColor: isDark ? const Color(0xFF2A2A2A) : Colors.grey[100],
          selectedColor: AppTheme.primary.withValues(alpha: 0.2),
          checkmarkColor: AppTheme.primary,
          padding: EdgeInsets.symmetric(
            horizontal: isMobile ? 8 : 12,
            vertical: isMobile ? 6 : 8,
          ),
        );
      }).toList(),
    );
  }
}

class _ReasonField extends StatelessWidget {
  final TextEditingController controller;
  final String label;
  final bool isDark;

  const _ReasonField({
    required this.controller,
    required this.label,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    final bool isMobile = !context.isWeb;
    final borderColor = isDark ? Colors.grey[700]! : Colors.grey[300]!;

    return TextField(
      controller: controller,
      style: TextStyle(color: isDark ? Colors.white : Colors.black87),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: TextStyle(
          color: isDark ? Colors.white60 : Colors.grey[600],
        ),
        border: OutlineInputBorder(borderSide: BorderSide(color: borderColor)),
        enabledBorder: OutlineInputBorder(
          borderSide: BorderSide(color: borderColor),
        ),
        focusedBorder: const OutlineInputBorder(
          borderSide: BorderSide(color: AppTheme.primary, width: 2),
        ),
        fillColor: isDark ? const Color(0xFF2A2A2A) : Colors.white,
        filled: true,
        contentPadding: EdgeInsets.symmetric(
          horizontal: isMobile ? 12 : 16,
          vertical: isMobile ? 10 : 14,
        ),
      ),
      maxLines: 1,
    );
  }
}

// ==================== ADD SCHEDULE DIALOG ====================
class _AddScheduleDialog extends StatefulWidget {
  final String barberId;
  final String salonId;
  final String salonTimezone;
  final String userTimezone;
  final List<Map<String, dynamic>> existingSchedules;
  final TimeOfDay? defaultOpenTime;
  final TimeOfDay? defaultCloseTime;
  final bool isDark;

  const _AddScheduleDialog({
    required this.barberId,
    required this.salonId,
    required this.salonTimezone,
    required this.userTimezone,
    required this.existingSchedules,
    this.defaultOpenTime,
    this.defaultCloseTime,
    required this.isDark,
  });

  @override
  State<_AddScheduleDialog> createState() => _AddScheduleDialogState();
}

class _AddScheduleDialogState extends State<_AddScheduleDialog> {
  final supabase = Supabase.instance.client;

  int? _selectedDay;
  late TimeOfDay _startTime;
  late TimeOfDay _endTime;
  bool _isWorking = true;
  bool _isLoading = false;

  List<int> get _availableDays {
    final existingDays = widget.existingSchedules
        .where((s) => s['day_of_week'] != null)
        .map((s) => s['day_of_week'] as int)
        .toSet();
    return _kDays
        .where((d) => !existingDays.contains(d['id']))
        .map((d) => d['id'] as int)
        .toList();
  }

  String _localTimeToUtc(TimeOfDay localTime) {
    return TimezoneService.timeOfDayToUtcWithTimezone(
      localTime,
      widget.salonTimezone,
    );
  }

  @override
  void initState() {
    super.initState();
    _startTime = widget.defaultOpenTime ?? _kDefaultOpenTime;
    _endTime = widget.defaultCloseTime ?? _kDefaultCloseTime;
  }

  @override
  Widget build(BuildContext context) {
    return _DialogShell(
      isDark: widget.isDark,
      title: 'Add Schedule',
      timezoneHint:
          'All times in business timezone (${TimezoneService.getTimezoneNameFor(widget.salonTimezone)})',
      children: [
        _DialogLabel('Select Day', isDark: widget.isDark),
        _DayChips(
          selectedDay: _selectedDay,
          availableDays: _availableDays,
          isDark: widget.isDark,
          onSelected: (day) => setState(() => _selectedDay = day),
        ),
        if (_availableDays.isEmpty && _selectedDay == null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'All days already have schedules!',
              style: TextStyle(
                color: widget.isDark ? Colors.orange[300] : Colors.orange[700],
                fontSize: 12,
              ),
            ),
          ),
        const SizedBox(height: 16),
        _TimeRangeRow(
          startTime: _startTime,
          endTime: _endTime,
          onStartSelected: (t) => setState(() => _startTime = t),
          onEndSelected: (t) => setState(() => _endTime = t),
          isDark: widget.isDark,
        ),
        _UserTimeReference(
          start: _startTime,
          end: _endTime,
          salonTimezone: widget.salonTimezone,
          userTimezone: widget.userTimezone,
          isDark: widget.isDark,
        ),
        if (_isWorking)
          _SalonHoursNote(
            start: _startTime,
            end: _endTime,
            salonOpen: widget.defaultOpenTime,
            salonClose: widget.defaultCloseTime,
            isDark: widget.isDark,
          ),
        const SizedBox(height: 16),
        _WorkingSwitchCard(
          isWorking: _isWorking,
          onChanged: (v) => setState(() => _isWorking = v),
          isDark: widget.isDark,
          title: 'Working Day',
          subtitle: _isWorking
              ? 'This day will be available for bookings'
              : 'This day will be marked as day off',
        ),
        const SizedBox(height: 24),
        _DialogActions(
          isDark: widget.isDark,
          confirmLabel: 'Add Schedule',
          isLoading: _isLoading,
          onConfirm: (_selectedDay != null && !_isLoading)
              ? _saveSchedule
              : null,
        ),
      ],
    );
  }

  Future<void> _saveSchedule() async {
    if (!_isEndAfterStart(_startTime, _endTime)) {
      _showDialogError(
        context,
        widget.isDark,
        'End time must be after start time',
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      final salonIdInt = int.parse(widget.salonId);
      final startTimeString = _localTimeToUtc(_startTime);
      final endTimeString = _localTimeToUtc(_endTime);

      // a narrower window / day off can leave bookings without availability
      final go = await _confirmImpact(
        context: context,
        supabase: supabase,
        isDark: widget.isDark,
        salonId: salonIdInt,
        barberId: widget.barberId,
        mode: 'window',
        dayOfWeek: _selectedDay,
        newStartUtc: startTimeString,
        newEndUtc: endTimeString,
        off: !_isWorking,
        title: 'Bookings will be affected',
        confirmLabel: 'Save anyway',
      );
      if (!go) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }

      await supabase.from('barber_schedules').insert({
        'barber_id': widget.barberId,
        'salon_id': salonIdInt,
        'day_of_week': _selectedDay,
        'start_time': startTimeString,
        'end_time': endTimeString,
        'is_working': _isWorking,
      });
      if (mounted) Navigator.pop(context, {'success': true});
    } catch (e) {
      debugPrint('Error saving schedule: $e');
      if (mounted) {
        _showDialogError(
          context,
          widget.isDark,
          _dbErrorMessage(e, 'This day already has a schedule.'),
        );
        setState(() => _isLoading = false);
      }
    }
  }
}

// ==================== EDIT SCHEDULE DIALOG ====================
class _EditScheduleDialog extends StatefulWidget {
  final Map<String, dynamic> schedule;
  final String salonTimezone;
  final String userTimezone; // for the "Your time" reference
  final TimeOfDay? defaultOpenTime;
  final TimeOfDay? defaultCloseTime;
  final bool isDark;

  const _EditScheduleDialog({
    required this.schedule,
    required this.salonTimezone,
    required this.userTimezone,
    this.defaultOpenTime,
    this.defaultCloseTime,
    required this.isDark,
  });

  @override
  State<_EditScheduleDialog> createState() => _EditScheduleDialogState();
}

class _EditScheduleDialogState extends State<_EditScheduleDialog> {
  late TimeOfDay _startTime;
  late TimeOfDay _endTime;
  late bool _isWorking;
  bool _isLoading = false;
  final supabase = Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _startTime = TimezoneService.utcToTimeOfDayWithTimezone(
      widget.schedule['start_time'],
      widget.salonTimezone,
    );
    _endTime = TimezoneService.utcToTimeOfDayWithTimezone(
      widget.schedule['end_time'],
      widget.salonTimezone,
    );
    _isWorking = widget.schedule['is_working'] ?? true;
  }

  String _localTimeToUtc(TimeOfDay localTime) {
    return TimezoneService.timeOfDayToUtcWithTimezone(
      localTime,
      widget.salonTimezone,
    );
  }

  @override
  Widget build(BuildContext context) {
    final dayName = _kDayNames[widget.schedule['day_of_week']] ?? 'Unknown';

    return _DialogShell(
      isDark: widget.isDark,
      title: 'Edit Schedule - $dayName',
      timezoneHint:
          'All times in business timezone (${TimezoneService.getTimezoneNameFor(widget.salonTimezone)})',
      children: [
        _TimeRangeRow(
          startTime: _startTime,
          endTime: _endTime,
          onStartSelected: (t) => setState(() => _startTime = t),
          onEndSelected: (t) => setState(() => _endTime = t),
          isDark: widget.isDark,
        ),
        _UserTimeReference(
          start: _startTime,
          end: _endTime,
          salonTimezone: widget.salonTimezone,
          userTimezone: widget.userTimezone,
          isDark: widget.isDark,
        ),
        if (_isWorking)
          _SalonHoursNote(
            start: _startTime,
            end: _endTime,
            salonOpen: widget.defaultOpenTime,
            salonClose: widget.defaultCloseTime,
            isDark: widget.isDark,
          ),
        const SizedBox(height: 16),
        _WorkingSwitchCard(
          isWorking: _isWorking,
          onChanged: (v) => setState(() => _isWorking = v),
          isDark: widget.isDark,
          title: 'Working Day',
          subtitle: _isWorking
              ? 'This day will be available for bookings'
              : 'This day will be marked as day off',
        ),
        const SizedBox(height: 24),
        _DialogActions(
          isDark: widget.isDark,
          confirmLabel: 'Update Schedule',
          isLoading: _isLoading,
          onConfirm: _isLoading ? null : _updateSchedule,
        ),
      ],
    );
  }

  Future<void> _updateSchedule() async {
    if (!_isEndAfterStart(_startTime, _endTime)) {
      _showDialogError(
        context,
        widget.isDark,
        'End time must be after start time',
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      final startTimeString = _localTimeToUtc(_startTime);
      final endTimeString = _localTimeToUtc(_endTime);

      final go = await _confirmImpact(
        context: context,
        supabase: supabase,
        isDark: widget.isDark,
        salonId: (widget.schedule['salon_id'] as num).toInt(),
        barberId: widget.schedule['barber_id'] as String,
        mode: 'window',
        dayOfWeek: (widget.schedule['day_of_week'] as num).toInt(),
        newStartUtc: startTimeString,
        newEndUtc: endTimeString,
        off: !_isWorking,
        title: 'Bookings will be affected',
        confirmLabel: 'Save anyway',
      );
      if (!go) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }

      await supabase
          .from('barber_schedules')
          .update({
            'start_time': startTimeString,
            'end_time': endTimeString,
            'is_working': _isWorking,
          })
          .eq('id', widget.schedule['id']);
      if (mounted) Navigator.pop(context, {'success': true});
    } catch (e) {
      debugPrint('Error updating schedule: $e');
      if (mounted) {
        _showDialogError(
          context,
          widget.isDark,
          _dbErrorMessage(e, 'This day already has a schedule.'),
        );
        setState(() => _isLoading = false);
      }
    }
  }
}

// ==================== ADD BREAK DIALOG ====================
class _AddBreakDialog extends StatefulWidget {
  final String barberId;
  final String salonId;
  final String salonTimezone;
  final String userTimezone;
  final List<Map<String, dynamic>> existingBreaks;
  final List<Map<String, dynamic>> breakTypes;
  final TimeOfDay? defaultOpenTime;
  final TimeOfDay? defaultCloseTime;
  final bool isDark;

  const _AddBreakDialog({
    required this.barberId,
    required this.salonId,
    required this.salonTimezone,
    required this.userTimezone,
    required this.existingBreaks,
    required this.breakTypes,
    this.defaultOpenTime,
    this.defaultCloseTime,
    required this.isDark,
  });

  @override
  State<_AddBreakDialog> createState() => _AddBreakDialogState();
}

class _AddBreakDialogState extends State<_AddBreakDialog> {
  final supabase = Supabase.instance.client;

  int? _selectedDay;
  late TimeOfDay _startTime;
  late TimeOfDay _endTime;
  String _selectedBreakType = 'lunch';
  bool _isLoading = false;

  /// A barber can have ONE break of each TYPE per weekday (lunch + tea +
  /// custom): the days that already have a break of the SELECTED type are
  /// locked.
  List<int> get _availableDays {
    final takenDays = widget.existingBreaks
        .where(
          (b) =>
              b['day_of_week'] != null &&
              (b['break_type'] ?? 'custom').toString() == _selectedBreakType,
        )
        .map((b) => b['day_of_week'] as int)
        .toSet();
    return _kDays
        .where((d) => !takenDays.contains(d['id']))
        .map((d) => d['id'] as int)
        .toList();
  }

  String get _selectedTypeName {
    for (final t in widget.breakTypes) {
      if (t['id'] == _selectedBreakType) return t['name'] as String;
    }
    return 'break';
  }

  String _localTimeToUtc(TimeOfDay localTime) {
    return TimezoneService.timeOfDayToUtcWithTimezone(
      localTime,
      widget.salonTimezone,
    );
  }

  @override
  void initState() {
    super.initState();
    final defaultOpen = widget.defaultOpenTime ?? _kDefaultOpenTime;
    final defaultClose = widget.defaultCloseTime ?? _kDefaultCloseTime;

    final lunchHour = defaultOpen.hour + 4;
    if (lunchHour + 1 <= defaultClose.hour && lunchHour < 23) {
      _startTime = TimeOfDay(hour: lunchHour, minute: 0);
      _endTime = TimeOfDay(hour: lunchHour + 1, minute: 0);
    } else {
      _startTime = defaultOpen;
      _endTime = defaultClose;
    }
  }

  @override
  Widget build(BuildContext context) {
    return _DialogShell(
      isDark: widget.isDark,
      title: 'Add Break',
      timezoneHint:
          'All times in business timezone (${TimezoneService.getTimezoneNameFor(widget.salonTimezone)})',
      children: [
        _DialogLabel('Break Type', isDark: widget.isDark),
        _BreakTypeChips(
          types: widget.breakTypes,
          selected: _selectedBreakType,
          isDark: widget.isDark,
          onSelected: (id) => setState(() {
            _selectedBreakType = id;
            // the picked day may already have a break of the NEW type
            if (_selectedDay != null &&
                !_availableDays.contains(_selectedDay)) {
              _selectedDay = null;
            }
          }),
        ),
        const SizedBox(height: 16),
        _DialogLabel('Select Day', isDark: widget.isDark),
        _DayChips(
          selectedDay: _selectedDay,
          availableDays: _availableDays,
          isDark: widget.isDark,
          onSelected: (day) => setState(() => _selectedDay = day),
        ),
        if (_availableDays.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'Every day already has a $_selectedTypeName. Pick another break type.',
              style: TextStyle(
                color: widget.isDark ? Colors.orange[300] : Colors.orange[700],
                fontSize: 12,
              ),
            ),
          ),
        const SizedBox(height: 16),
        _TimeRangeRow(
          startTime: _startTime,
          endTime: _endTime,
          onStartSelected: (t) => setState(() => _startTime = t),
          onEndSelected: (t) => setState(() => _endTime = t),
          isDark: widget.isDark,
        ),
        _UserTimeReference(
          start: _startTime,
          end: _endTime,
          salonTimezone: widget.salonTimezone,
          userTimezone: widget.userTimezone,
          isDark: widget.isDark,
        ),
        const SizedBox(height: 24),
        _DialogActions(
          isDark: widget.isDark,
          confirmLabel: 'Add Break',
          isLoading: _isLoading,
          onConfirm: (_selectedDay != null && !_isLoading) ? _saveBreak : null,
        ),
      ],
    );
  }

  Future<void> _saveBreak() async {
    if (!_isEndAfterStart(_startTime, _endTime)) {
      _showDialogError(
        context,
        widget.isDark,
        'End time must be after start time',
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      final salonIdInt = int.parse(widget.salonId);
      final startTimeString = _localTimeToUtc(_startTime);
      final endTimeString = _localTimeToUtc(_endTime);

      // a new break can overlap existing bookings
      final go = await _confirmImpact(
        context: context,
        supabase: supabase,
        isDark: widget.isDark,
        salonId: salonIdInt,
        barberId: widget.barberId,
        mode: 'break',
        dayOfWeek: _selectedDay,
        newStartUtc: startTimeString,
        newEndUtc: endTimeString,
        title: 'Bookings overlap this break',
        confirmLabel: 'Add break anyway',
      );
      if (!go) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }

      await supabase.from('barber_breaks').insert({
        'barber_id': widget.barberId,
        'salon_id': salonIdInt,
        'day_of_week': _selectedDay,
        'start_time': startTimeString,
        'end_time': endTimeString,
        'break_type': _selectedBreakType,
      });
      if (mounted) Navigator.pop(context, {'success': true});
    } catch (e) {
      debugPrint('Error saving break: $e');
      if (mounted) {
        _showDialogError(
          context,
          widget.isDark,
          _dbErrorMessage(e, 'This day already has a break of this type.'),
        );
        setState(() => _isLoading = false);
      }
    }
  }
}

// ==================== EDIT BREAK DIALOG ====================
class _EditBreakDialog extends StatefulWidget {
  final Map<String, dynamic> breakItem;
  final String salonTimezone;
  final String userTimezone;
  final List<Map<String, dynamic>> breakTypes;
  // break types that already exist on this weekday (other rows)
  final Set<String> usedTypes;
  final TimeOfDay? defaultOpenTime;
  final TimeOfDay? defaultCloseTime;
  final bool isDark;

  const _EditBreakDialog({
    required this.breakItem,
    required this.salonTimezone,
    required this.userTimezone,
    required this.breakTypes,
    required this.usedTypes,
    this.defaultOpenTime,
    this.defaultCloseTime,
    required this.isDark,
  });

  @override
  State<_EditBreakDialog> createState() => _EditBreakDialogState();
}

class _EditBreakDialogState extends State<_EditBreakDialog> {
  late TimeOfDay _startTime;
  late TimeOfDay _endTime;
  late String _selectedBreakType;
  bool _isLoading = false;
  final supabase = Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _startTime = TimezoneService.utcToTimeOfDayWithTimezone(
      widget.breakItem['start_time'],
      widget.salonTimezone,
    );
    _endTime = TimezoneService.utcToTimeOfDayWithTimezone(
      widget.breakItem['end_time'],
      widget.salonTimezone,
    );
    _selectedBreakType = widget.breakItem['break_type'] ?? 'lunch';
  }

  String _localTimeToUtc(TimeOfDay localTime) {
    return TimezoneService.timeOfDayToUtcWithTimezone(
      localTime,
      widget.salonTimezone,
    );
  }

  @override
  Widget build(BuildContext context) {
    final dayName = _kDayNames[widget.breakItem['day_of_week']] ?? 'Unknown';

    return _DialogShell(
      isDark: widget.isDark,
      title: 'Edit Break - $dayName',
      timezoneHint:
          'All times in business timezone (${TimezoneService.getTimezoneNameFor(widget.salonTimezone)})',
      children: [
        _DialogLabel('Break Type', isDark: widget.isDark),
        _BreakTypeChips(
          types: widget.breakTypes,
          selected: _selectedBreakType,
          isDark: widget.isDark,
          disabledTypes: widget.usedTypes,
          onSelected: (id) => setState(() => _selectedBreakType = id),
        ),
        const SizedBox(height: 16),
        _TimeRangeRow(
          startTime: _startTime,
          endTime: _endTime,
          onStartSelected: (t) => setState(() => _startTime = t),
          onEndSelected: (t) => setState(() => _endTime = t),
          isDark: widget.isDark,
        ),
        _UserTimeReference(
          start: _startTime,
          end: _endTime,
          salonTimezone: widget.salonTimezone,
          userTimezone: widget.userTimezone,
          isDark: widget.isDark,
        ),
        const SizedBox(height: 24),
        _DialogActions(
          isDark: widget.isDark,
          confirmLabel: 'Update Break',
          isLoading: _isLoading,
          onConfirm: _isLoading ? null : _updateBreak,
        ),
      ],
    );
  }

  Future<void> _updateBreak() async {
    if (!_isEndAfterStart(_startTime, _endTime)) {
      _showDialogError(
        context,
        widget.isDark,
        'End time must be after start time',
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      final startTimeString = _localTimeToUtc(_startTime);
      final endTimeString = _localTimeToUtc(_endTime);

      final go = await _confirmImpact(
        context: context,
        supabase: supabase,
        isDark: widget.isDark,
        salonId: (widget.breakItem['salon_id'] as num).toInt(),
        barberId: widget.breakItem['barber_id'] as String,
        mode: 'break',
        dayOfWeek: (widget.breakItem['day_of_week'] as num).toInt(),
        newStartUtc: startTimeString,
        newEndUtc: endTimeString,
        title: 'Bookings overlap this break',
        confirmLabel: 'Save anyway',
      );
      if (!go) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }

      await supabase
          .from('barber_breaks')
          .update({
            'start_time': startTimeString,
            'end_time': endTimeString,
            'break_type': _selectedBreakType,
          })
          .eq('id', widget.breakItem['id']);
      if (mounted) Navigator.pop(context, {'success': true});
    } catch (e) {
      debugPrint('Error updating break: $e');
      if (mounted) {
        _showDialogError(
          context,
          widget.isDark,
          _dbErrorMessage(e, 'This day already has a break of this type.'),
        );
        setState(() => _isLoading = false);
      }
    }
  }
}

// ==================== ADD SPECIAL SCHEDULE DIALOG ====================
class _AddSpecialScheduleDialog extends StatefulWidget {
  final String barberId;
  final String salonId;
  final String salonTimezone;
  final String userTimezone;
  final Map<DateTime, String> holidays;
  final TimeOfDay? defaultOpenTime;
  final TimeOfDay? defaultCloseTime;
  final bool isDark;

  const _AddSpecialScheduleDialog({
    required this.barberId,
    required this.salonId,
    required this.salonTimezone,
    required this.userTimezone,
    required this.holidays,
    this.defaultOpenTime,
    this.defaultCloseTime,
    required this.isDark,
  });

  @override
  State<_AddSpecialScheduleDialog> createState() =>
      _AddSpecialScheduleDialogState();
}

class _AddSpecialScheduleDialogState extends State<_AddSpecialScheduleDialog> {
  final supabase = Supabase.instance.client;

  DateTime? _selectedDate;
  _SalonDayInfo? _dayInfo; // salon hours / holiday of the picked date
  late TimeOfDay _startTime;
  late TimeOfDay _endTime;
  bool _isWorking = true;
  final TextEditingController _reasonController = TextEditingController();
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    _startTime = widget.defaultOpenTime ?? _kDefaultOpenTime;
    _endTime = widget.defaultCloseTime ?? _kDefaultCloseTime;
  }

  @override
  void dispose() {
    _reasonController.dispose();
    super.dispose();
  }

  String _localTimeToUtc(TimeOfDay localTime) {
    return TimezoneService.timeOfDayToUtcWithTimezone(
      localTime,
      widget.salonTimezone,
    );
  }

  Future<void> _onDatePicked(DateTime d) async {
    setState(() {
      _selectedDate = d;
      _dayInfo = null;
    });
    final info = await _loadSalonDayInfo(
      supabase,
      int.parse(widget.salonId),
      d,
    );
    if (!mounted || _selectedDate != d) return;
    setState(() => _dayInfo = info);
  }

  /// the salon is closed on the picked date: nothing can be saved
  bool get _isClosedDate =>
      _selectedDate != null &&
      (widget.holidays.containsKey(_dateOnly(_selectedDate!)) ||
          (_dayInfo?.isHoliday ?? false));

  @override
  Widget build(BuildContext context) {
    // the salon's hours of the PICKED date (a salon can have special hours)
    final salonOpen = _dayInfo?.open ?? widget.defaultOpenTime;
    final salonClose = _dayInfo?.close ?? widget.defaultCloseTime;

    return _DialogShell(
      isDark: widget.isDark,
      title: 'Add Special Schedule',
      timezoneHint:
          'All times in business timezone (${TimezoneService.getTimezoneNameFor(widget.salonTimezone)})',
      children: [
        _DialogLabel('Select Date', isDark: widget.isDark),
        _DateField(
          date: _selectedDate,
          isDark: widget.isDark,
          salonTimezone: widget.salonTimezone,
          holidays: widget.holidays,
          onPicked: _onDatePicked,
        ),
        _SalonDayNote(info: _dayInfo, isDark: widget.isDark),
        const SizedBox(height: 16),
        _TimeRangeRow(
          startTime: _startTime,
          endTime: _endTime,
          onStartSelected: (t) => setState(() => _startTime = t),
          onEndSelected: (t) => setState(() => _endTime = t),
          isDark: widget.isDark,
        ),
        _UserTimeReference(
          start: _startTime,
          end: _endTime,
          salonTimezone: widget.salonTimezone,
          userTimezone: widget.userTimezone,
          isDark: widget.isDark,
        ),
        if (_isWorking)
          _SalonHoursNote(
            start: _startTime,
            end: _endTime,
            salonOpen: salonOpen,
            salonClose: salonClose,
            isDark: widget.isDark,
          ),
        const SizedBox(height: 16),
        _ReasonField(
          controller: _reasonController,
          label: 'Reason (e.g., Training, Holiday)',
          isDark: widget.isDark,
        ),
        const SizedBox(height: 16),
        _WorkingSwitchCard(
          isWorking: _isWorking,
          onChanged: (v) => setState(() => _isWorking = v),
          isDark: widget.isDark,
          title: _isWorking ? 'Working on this day' : 'Not working on this day',
        ),
        const SizedBox(height: 24),
        _DialogActions(
          isDark: widget.isDark,
          confirmLabel: 'Add Special Schedule',
          isLoading: _isLoading,
          onConfirm: (_selectedDate != null && !_isLoading && !_isClosedDate)
              ? _saveSpecialSchedule
              : null,
        ),
      ],
    );
  }

  Future<void> _saveSpecialSchedule() async {
    if (!_isEndAfterStart(_startTime, _endTime)) {
      _showDialogError(
        context,
        widget.isDark,
        'End time must be after start time',
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      final salonIdInt = int.parse(widget.salonId);
      final startTimeString = _localTimeToUtc(_startTime);
      final endTimeString = _localTimeToUtc(_endTime);

      final go = await _confirmImpact(
        context: context,
        supabase: supabase,
        isDark: widget.isDark,
        salonId: salonIdInt,
        barberId: widget.barberId,
        mode: 'window',
        date: _selectedDate,
        newStartUtc: startTimeString,
        newEndUtc: endTimeString,
        off: !_isWorking,
        title: 'Bookings will be affected',
        confirmLabel: 'Save anyway',
      );
      if (!go) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }

      await supabase.from('barber_special_schedules').insert({
        'barber_id': widget.barberId,
        'salon_id': salonIdInt,
        'schedule_date': DateFormat('yyyy-MM-dd').format(_selectedDate!),
        'start_time': startTimeString,
        'end_time': endTimeString,
        'is_working': _isWorking,
        'reason': _reasonController.text.trim().isNotEmpty
            ? _reasonController.text.trim()
            : null,
      });
      if (mounted) Navigator.pop(context, {'success': true});
    } catch (e) {
      debugPrint('Error saving special schedule: $e');
      if (mounted) {
        _showDialogError(
          context,
          widget.isDark,
          _dbErrorMessage(
            e,
            'This employee already has a special schedule on this date.',
          ),
        );
        setState(() => _isLoading = false);
      }
    }
  }
}

// ==================== EDIT SPECIAL SCHEDULE DIALOG ====================
class _EditSpecialScheduleDialog extends StatefulWidget {
  final Map<String, dynamic> schedule;
  final String salonTimezone;
  final String userTimezone;
  final Map<DateTime, String> holidays;
  final TimeOfDay? defaultOpenTime;
  final TimeOfDay? defaultCloseTime;
  final bool isDark;

  const _EditSpecialScheduleDialog({
    required this.schedule,
    required this.salonTimezone,
    required this.userTimezone,
    required this.holidays,
    this.defaultOpenTime,
    this.defaultCloseTime,
    required this.isDark,
  });

  @override
  State<_EditSpecialScheduleDialog> createState() =>
      _EditSpecialScheduleDialogState();
}

class _EditSpecialScheduleDialogState
    extends State<_EditSpecialScheduleDialog> {
  late TimeOfDay _startTime;
  late TimeOfDay _endTime;
  late bool _isWorking;
  final TextEditingController _reasonController = TextEditingController();
  bool _isLoading = false;
  _SalonDayInfo? _dayInfo; // salon hours / holiday of this date
  final supabase = Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _startTime = TimezoneService.utcToTimeOfDayWithTimezone(
      widget.schedule['start_time'],
      widget.salonTimezone,
    );
    _endTime = TimezoneService.utcToTimeOfDayWithTimezone(
      widget.schedule['end_time'],
      widget.salonTimezone,
    );
    _isWorking = widget.schedule['is_working'] ?? true;
    _reasonController.text = widget.schedule['reason'] ?? '';
    _loadDayInfo();
  }

  Future<void> _loadDayInfo() async {
    final info = await _loadSalonDayInfo(
      supabase,
      (widget.schedule['salon_id'] as num).toInt(),
      DateTime.parse(widget.schedule['schedule_date']),
    );
    if (mounted) setState(() => _dayInfo = info);
  }

  @override
  void dispose() {
    _reasonController.dispose();
    super.dispose();
  }

  String _localTimeToUtc(TimeOfDay localTime) {
    return TimezoneService.timeOfDayToUtcWithTimezone(
      localTime,
      widget.salonTimezone,
    );
  }

  @override
  Widget build(BuildContext context) {
    final date = DateTime.parse(widget.schedule['schedule_date']);
    final holidayName = widget.holidays[_dateOnly(date)];
    final salonOpen = _dayInfo?.open ?? widget.defaultOpenTime;
    final salonClose = _dayInfo?.close ?? widget.defaultCloseTime;

    return _DialogShell(
      isDark: widget.isDark,
      title: 'Edit Special Schedule - ${DateFormat('yyyy-MM-dd').format(date)}',
      timezoneHint:
          'All times in business timezone (${TimezoneService.getTimezoneNameFor(widget.salonTimezone)})',
      children: [
        _HolidayNote(holidayName: holidayName, isDark: widget.isDark),
        _TimeRangeRow(
          startTime: _startTime,
          endTime: _endTime,
          onStartSelected: (t) => setState(() => _startTime = t),
          onEndSelected: (t) => setState(() => _endTime = t),
          isDark: widget.isDark,
        ),
        _UserTimeReference(
          start: _startTime,
          end: _endTime,
          salonTimezone: widget.salonTimezone,
          userTimezone: widget.userTimezone,
          isDark: widget.isDark,
        ),
        if (holidayName == null)
          _SalonDayNote(info: _dayInfo, isDark: widget.isDark),
        if (_isWorking && holidayName == null)
          _SalonHoursNote(
            start: _startTime,
            end: _endTime,
            salonOpen: salonOpen,
            salonClose: salonClose,
            isDark: widget.isDark,
          ),
        const SizedBox(height: 16),
        _ReasonField(
          controller: _reasonController,
          label: 'Reason',
          isDark: widget.isDark,
        ),
        const SizedBox(height: 16),
        _WorkingSwitchCard(
          isWorking: _isWorking,
          onChanged: (v) => setState(() => _isWorking = v),
          isDark: widget.isDark,
          title: _isWorking ? 'Working on this day' : 'Not working on this day',
        ),
        const SizedBox(height: 24),
        _DialogActions(
          isDark: widget.isDark,
          confirmLabel: 'Update',
          isLoading: _isLoading,
          onConfirm: _isLoading ? null : _updateSpecialSchedule,
        ),
      ],
    );
  }

  Future<void> _updateSpecialSchedule() async {
    if (!_isEndAfterStart(_startTime, _endTime)) {
      _showDialogError(
        context,
        widget.isDark,
        'End time must be after start time',
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      final startTimeString = _localTimeToUtc(_startTime);
      final endTimeString = _localTimeToUtc(_endTime);

      final go = await _confirmImpact(
        context: context,
        supabase: supabase,
        isDark: widget.isDark,
        salonId: (widget.schedule['salon_id'] as num).toInt(),
        barberId: widget.schedule['barber_id'] as String,
        mode: 'window',
        date: DateTime.parse(widget.schedule['schedule_date']),
        newStartUtc: startTimeString,
        newEndUtc: endTimeString,
        off: !_isWorking,
        title: 'Bookings will be affected',
        confirmLabel: 'Save anyway',
      );
      if (!go) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }

      await supabase
          .from('barber_special_schedules')
          .update({
            'start_time': startTimeString,
            'end_time': endTimeString,
            'is_working': _isWorking,
            'reason': _reasonController.text.trim().isNotEmpty
                ? _reasonController.text.trim()
                : null,
          })
          .eq('id', widget.schedule['id']);
      if (mounted) Navigator.pop(context, {'success': true});
    } catch (e) {
      debugPrint('Error updating special schedule: $e');
      if (mounted) {
        _showDialogError(
          context,
          widget.isDark,
          _dbErrorMessage(
            e,
            'This employee already has a special schedule on this date.',
          ),
        );
        setState(() => _isLoading = false);
      }
    }
  }
}

// ==================== ADD SPECIAL BREAK DIALOG ====================
class _AddSpecialBreakDialog extends StatefulWidget {
  final String barberId;
  final String salonId;
  final String salonTimezone;
  final String userTimezone;
  final Map<DateTime, String> holidays;
  final List<Map<String, dynamic>> existingSpecialBreaks;
  final List<Map<String, dynamic>> breakTypes;
  final TimeOfDay? defaultOpenTime;
  final TimeOfDay? defaultCloseTime;
  final bool isDark;

  const _AddSpecialBreakDialog({
    required this.barberId,
    required this.salonId,
    required this.salonTimezone,
    required this.userTimezone,
    required this.holidays,
    required this.existingSpecialBreaks,
    required this.breakTypes,
    this.defaultOpenTime,
    this.defaultCloseTime,
    required this.isDark,
  });

  @override
  State<_AddSpecialBreakDialog> createState() => _AddSpecialBreakDialogState();
}

class _AddSpecialBreakDialogState extends State<_AddSpecialBreakDialog> {
  final supabase = Supabase.instance.client;

  DateTime? _selectedDate;
  _SalonDayInfo? _dayInfo;
  late TimeOfDay _startTime;
  late TimeOfDay _endTime;
  String _selectedBreakType = 'lunch';
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    final defaultOpen = widget.defaultOpenTime ?? _kDefaultOpenTime;
    final defaultClose = widget.defaultCloseTime ?? _kDefaultCloseTime;

    final lunchHour = defaultOpen.hour + 4;
    if (lunchHour + 1 <= defaultClose.hour && lunchHour < 23) {
      _startTime = TimeOfDay(hour: lunchHour, minute: 0);
      _endTime = TimeOfDay(hour: lunchHour + 1, minute: 0);
    } else {
      _startTime = defaultOpen;
      _endTime = defaultClose;
    }
  }

  String _localTimeToUtc(TimeOfDay localTime) {
    return TimezoneService.timeOfDayToUtcWithTimezone(
      localTime,
      widget.salonTimezone,
    );
  }

  /// the break types this barber already has on the picked date
  /// (one special break of each TYPE per date)
  Set<String> get _usedTypes {
    if (_selectedDate == null) return {};
    final key = DateFormat('yyyy-MM-dd').format(_selectedDate!);
    return widget.existingSpecialBreaks
        .where((b) => b['break_date']?.toString().startsWith(key) == true)
        .map((b) => (b['break_type'] ?? 'custom').toString())
        .toSet();
  }

  bool get _allTypesUsed => _usedTypes.length >= widget.breakTypes.length;

  bool get _isClosedDate =>
      _selectedDate != null &&
      (widget.holidays.containsKey(_dateOnly(_selectedDate!)) ||
          (_dayInfo?.isHoliday ?? false));

  Future<void> _onDatePicked(DateTime d) async {
    setState(() {
      _selectedDate = d;
      _dayInfo = null;
      // keep the chosen type if it is free on this date, else the first free
      final used = _usedTypes;
      if (used.contains(_selectedBreakType)) {
        for (final t in widget.breakTypes) {
          if (!used.contains(t['id'])) {
            _selectedBreakType = t['id'] as String;
            break;
          }
        }
      }
    });
    final info = await _loadSalonDayInfo(
      supabase,
      int.parse(widget.salonId),
      d,
    );
    if (!mounted || _selectedDate != d) return;
    setState(() => _dayInfo = info);
  }

  @override
  Widget build(BuildContext context) {
    final canSave =
        _selectedDate != null &&
        !_isLoading &&
        !_isClosedDate &&
        !_usedTypes.contains(_selectedBreakType);

    return _DialogShell(
      isDark: widget.isDark,
      title: 'Add Special Break',
      timezoneHint:
          'All times in business timezone (${TimezoneService.getTimezoneNameFor(widget.salonTimezone)})',
      children: [
        _DialogLabel('Select Date', isDark: widget.isDark),
        _DateField(
          date: _selectedDate,
          isDark: widget.isDark,
          salonTimezone: widget.salonTimezone,
          holidays: widget.holidays,
          onPicked: _onDatePicked,
        ),
        _SalonDayNote(info: _dayInfo, isDark: widget.isDark),
        const SizedBox(height: 16),
        _DialogLabel('Break Type', isDark: widget.isDark),
        _BreakTypeChips(
          types: widget.breakTypes,
          selected: _selectedBreakType,
          isDark: widget.isDark,
          disabledTypes: _usedTypes,
          onSelected: (id) => setState(() => _selectedBreakType = id),
        ),
        if (_selectedDate != null && _allTypesUsed)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'This employee already has every break type on this date.',
              style: TextStyle(
                color: widget.isDark ? Colors.orange[300] : Colors.orange[700],
                fontSize: 12,
              ),
            ),
          ),
        const SizedBox(height: 16),
        _TimeRangeRow(
          startTime: _startTime,
          endTime: _endTime,
          onStartSelected: (t) => setState(() => _startTime = t),
          onEndSelected: (t) => setState(() => _endTime = t),
          isDark: widget.isDark,
        ),
        _UserTimeReference(
          start: _startTime,
          end: _endTime,
          salonTimezone: widget.salonTimezone,
          userTimezone: widget.userTimezone,
          isDark: widget.isDark,
        ),
        // a special break REPLACES all the normal breaks of that date
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            'A special break replaces the normal breaks of that date.',
            style: TextStyle(
              fontSize: 11,
              fontStyle: FontStyle.italic,
              color: widget.isDark ? Colors.white60 : Colors.grey[600],
            ),
          ),
        ),
        const SizedBox(height: 24),
        _DialogActions(
          isDark: widget.isDark,
          confirmLabel: 'Add Special Break',
          isLoading: _isLoading,
          onConfirm: canSave ? _saveSpecialBreak : null,
        ),
      ],
    );
  }

  Future<void> _saveSpecialBreak() async {
    if (!_isEndAfterStart(_startTime, _endTime)) {
      _showDialogError(
        context,
        widget.isDark,
        'End time must be after start time',
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      final salonIdInt = int.parse(widget.salonId);
      final startTimeString = _localTimeToUtc(_startTime);
      final endTimeString = _localTimeToUtc(_endTime);

      final go = await _confirmImpact(
        context: context,
        supabase: supabase,
        isDark: widget.isDark,
        salonId: salonIdInt,
        barberId: widget.barberId,
        mode: 'break',
        date: _selectedDate,
        newStartUtc: startTimeString,
        newEndUtc: endTimeString,
        title: 'Bookings overlap this break',
        confirmLabel: 'Add break anyway',
      );
      if (!go) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }

      await supabase.from('barber_special_breaks').insert({
        'barber_id': widget.barberId,
        'salon_id': salonIdInt,
        'break_date': DateFormat('yyyy-MM-dd').format(_selectedDate!),
        'start_time': startTimeString,
        'end_time': endTimeString,
        'break_type': _selectedBreakType,
      });
      if (mounted) Navigator.pop(context, {'success': true});
    } catch (e) {
      debugPrint('Error saving special break: $e');
      if (mounted) {
        _showDialogError(
          context,
          widget.isDark,
          _dbErrorMessage(
            e,
            'This employee already has a special break of this type on this date.',
          ),
        );
        setState(() => _isLoading = false);
      }
    }
  }
}

// ==================== EDIT SPECIAL BREAK DIALOG ====================
class _EditSpecialBreakDialog extends StatefulWidget {
  final Map<String, dynamic> breakItem;
  final String salonTimezone;
  final String userTimezone;
  final Map<DateTime, String> holidays;
  final List<Map<String, dynamic>> breakTypes;
  // break types that already exist on this date (other rows)
  final Set<String> usedTypes;
  final TimeOfDay? defaultOpenTime;
  final TimeOfDay? defaultCloseTime;
  final bool isDark;

  const _EditSpecialBreakDialog({
    required this.breakItem,
    required this.salonTimezone,
    required this.userTimezone,
    required this.holidays,
    required this.breakTypes,
    required this.usedTypes,
    this.defaultOpenTime,
    this.defaultCloseTime,
    required this.isDark,
  });

  @override
  State<_EditSpecialBreakDialog> createState() =>
      _EditSpecialBreakDialogState();
}

class _EditSpecialBreakDialogState extends State<_EditSpecialBreakDialog> {
  late TimeOfDay _startTime;
  late TimeOfDay _endTime;
  late String _selectedBreakType;
  bool _isLoading = false;
  final supabase = Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _startTime = TimezoneService.utcToTimeOfDayWithTimezone(
      widget.breakItem['start_time'],
      widget.salonTimezone,
    );
    _endTime = TimezoneService.utcToTimeOfDayWithTimezone(
      widget.breakItem['end_time'],
      widget.salonTimezone,
    );
    _selectedBreakType = widget.breakItem['break_type'] ?? 'lunch';
  }

  String _localTimeToUtc(TimeOfDay localTime) {
    return TimezoneService.timeOfDayToUtcWithTimezone(
      localTime,
      widget.salonTimezone,
    );
  }

  @override
  Widget build(BuildContext context) {
    final date = DateTime.parse(widget.breakItem['break_date']);
    final holidayName = widget.holidays[_dateOnly(date)];

    return _DialogShell(
      isDark: widget.isDark,
      title: 'Edit Special Break - ${DateFormat('yyyy-MM-dd').format(date)}',
      timezoneHint:
          'All times in business timezone (${TimezoneService.getTimezoneNameFor(widget.salonTimezone)})',
      children: [
        _HolidayNote(holidayName: holidayName, isDark: widget.isDark),
        _DialogLabel('Break Type', isDark: widget.isDark),
        _BreakTypeChips(
          types: widget.breakTypes,
          selected: _selectedBreakType,
          isDark: widget.isDark,
          disabledTypes: widget.usedTypes,
          onSelected: (id) => setState(() => _selectedBreakType = id),
        ),
        const SizedBox(height: 16),
        _TimeRangeRow(
          startTime: _startTime,
          endTime: _endTime,
          onStartSelected: (t) => setState(() => _startTime = t),
          onEndSelected: (t) => setState(() => _endTime = t),
          isDark: widget.isDark,
        ),
        _UserTimeReference(
          start: _startTime,
          end: _endTime,
          salonTimezone: widget.salonTimezone,
          userTimezone: widget.userTimezone,
          isDark: widget.isDark,
        ),
        const SizedBox(height: 24),
        _DialogActions(
          isDark: widget.isDark,
          confirmLabel: 'Update',
          isLoading: _isLoading,
          onConfirm: _isLoading ? null : _updateSpecialBreak,
        ),
      ],
    );
  }

  Future<void> _updateSpecialBreak() async {
    if (!_isEndAfterStart(_startTime, _endTime)) {
      _showDialogError(
        context,
        widget.isDark,
        'End time must be after start time',
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      final startTimeString = _localTimeToUtc(_startTime);
      final endTimeString = _localTimeToUtc(_endTime);

      final go = await _confirmImpact(
        context: context,
        supabase: supabase,
        isDark: widget.isDark,
        salonId: (widget.breakItem['salon_id'] as num).toInt(),
        barberId: widget.breakItem['barber_id'] as String,
        mode: 'break',
        date: DateTime.parse(widget.breakItem['break_date']),
        newStartUtc: startTimeString,
        newEndUtc: endTimeString,
        title: 'Bookings overlap this break',
        confirmLabel: 'Save anyway',
      );
      if (!go) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }

      await supabase
          .from('barber_special_breaks')
          .update({
            'start_time': startTimeString,
            'end_time': endTimeString,
            'break_type': _selectedBreakType,
            'is_skipped': false, // an edited break is taken on that day
          })
          .eq('id', widget.breakItem['id']);
      if (mounted) Navigator.pop(context, {'success': true});
    } catch (e) {
      debugPrint('Error updating special break: $e');
      if (mounted) {
        _showDialogError(
          context,
          widget.isDark,
          _dbErrorMessage(
            e,
            'This employee already has a special break of this type on this date.',
          ),
        );
        setState(() => _isLoading = false);
      }
    }
  }
}

// ==================== TIME PICKER FIELD ====================
class _TimePickerField extends StatefulWidget {
  final String label;
  final TimeOfDay? initialTime;
  final ValueChanged<TimeOfDay> onTimeSelected;
  final bool isDark;

  const _TimePickerField({
    required this.label,
    this.initialTime,
    required this.onTimeSelected,
    required this.isDark,
  });

  @override
  State<_TimePickerField> createState() => _TimePickerFieldState();
}

class _TimePickerFieldState extends State<_TimePickerField> {
  TimeOfDay? _selectedTime;

  @override
  void initState() {
    super.initState();
    _selectedTime = widget.initialTime;
  }

  String _formatTimeForDisplay(TimeOfDay time) => _formatTod(time);

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          widget.label,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: widget.isDark ? Colors.white70 : Colors.grey[700],
          ),
        ),
        const SizedBox(height: 8),
        GestureDetector(
          onTap: () async {
            final result = await showDialog<TimeOfDay>(
              context: context,
              builder: (dialogContext) => _EnhancedTimePicker(
                initialTime: _selectedTime,
                isDark: widget.isDark,
              ),
            );

            if (result != null) {
              setState(() => _selectedTime = result);
              widget.onTimeSelected(result);
            }
          },
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              border: Border.all(
                color: widget.isDark ? Colors.grey[700]! : Colors.grey[300]!,
                width: 1,
              ),
              borderRadius: BorderRadius.circular(12),
              color: widget.isDark ? const Color(0xFF2A2A2A) : Colors.white,
            ),
            child: Row(
              children: [
                Icon(
                  Icons.access_time,
                  size: 20,
                  color: _selectedTime != null
                      ? AppTheme.primary
                      : (widget.isDark ? Colors.white70 : Colors.grey[400]),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    _selectedTime != null
                        ? _formatTimeForDisplay(_selectedTime!)
                        : 'Select time',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w500,
                      color: _selectedTime != null
                          ? (widget.isDark ? Colors.white : Colors.black)
                          : (widget.isDark ? Colors.white70 : Colors.grey[500]),
                    ),
                  ),
                ),
                Icon(
                  Icons.arrow_drop_down,
                  color: widget.isDark ? Colors.white70 : Colors.grey,
                  size: 24,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

// ==================== ENHANCED TIME PICKER ====================
class _EnhancedTimePicker extends StatefulWidget {
  final TimeOfDay? initialTime;
  final bool isDark;

  const _EnhancedTimePicker({required this.initialTime, required this.isDark});

  @override
  State<_EnhancedTimePicker> createState() => _EnhancedTimePickerState();
}

class _EnhancedTimePickerState extends State<_EnhancedTimePicker> {
  late int _selectedHour;
  late int _selectedMinute;
  late String _selectedPeriod;

  late final FixedExtentScrollController _hourController;
  late final FixedExtentScrollController _minuteController;
  late final FixedExtentScrollController _periodController;

  final List<int> hours12 = [12, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11];
  final List<int> minutes = List.generate(60, (i) => i);
  final List<String> periods = ['AM', 'PM'];

  @override
  void initState() {
    super.initState();
    _initializeTime();

    _hourController = FixedExtentScrollController(
      initialItem: hours12.indexOf(_selectedHour).clamp(0, hours12.length - 1),
    );
    _minuteController = FixedExtentScrollController(
      initialItem: _selectedMinute.clamp(0, minutes.length - 1),
    );
    _periodController = FixedExtentScrollController(
      initialItem: periods.indexOf(_selectedPeriod).clamp(0, 1),
    );
  }

  @override
  void dispose() {
    _hourController.dispose();
    _minuteController.dispose();
    _periodController.dispose();
    super.dispose();
  }

  void _initializeTime() {
    final TimeOfDay source = widget.initialTime ?? TimeOfDay.now();
    final hour24 = source.hour;
    if (hour24 == 0) {
      _selectedHour = 12;
      _selectedPeriod = 'AM';
    } else if (hour24 == 12) {
      _selectedHour = 12;
      _selectedPeriod = 'PM';
    } else if (hour24 > 12) {
      _selectedHour = hour24 - 12;
      _selectedPeriod = 'PM';
    } else {
      _selectedHour = hour24;
      _selectedPeriod = 'AM';
    }
    _selectedMinute = source.minute;
  }

  void _confirmTime() {
    int hour24;
    if (_selectedPeriod == 'AM') {
      hour24 = _selectedHour == 12 ? 0 : _selectedHour;
    } else {
      hour24 = _selectedHour == 12 ? 12 : _selectedHour + 12;
    }
    final selectedTime = TimeOfDay(hour: hour24, minute: _selectedMinute);
    Navigator.of(context).pop(selectedTime);
  }

  void _cancelTime() => Navigator.of(context).pop();

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final isMobile = size.width < 600;

    return Dialog(
      backgroundColor: widget.isDark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: Container(
        width: isMobile ? double.infinity : 320,
        constraints: BoxConstraints(maxHeight: size.height * 0.9),
        padding: const EdgeInsets.all(20),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Select Time',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: widget.isDark ? Colors.white : Colors.black87,
                ),
              ),
              const SizedBox(height: 20),
              Container(
                padding: const EdgeInsets.symmetric(vertical: 16),
                decoration: BoxDecoration(
                  color: AppTheme.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      _selectedHour.toString().padLeft(2, '0'),
                      style: const TextStyle(
                        fontSize: 48,
                        fontWeight: FontWeight.bold,
                        color: AppTheme.primary,
                      ),
                    ),
                    const Text(
                      ':',
                      style: TextStyle(
                        fontSize: 48,
                        fontWeight: FontWeight.bold,
                        color: AppTheme.primary,
                      ),
                    ),
                    Text(
                      _selectedMinute.toString().padLeft(2, '0'),
                      style: const TextStyle(
                        fontSize: 48,
                        fontWeight: FontWeight.bold,
                        color: AppTheme.primary,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: widget.isDark
                            ? Colors.grey[800]
                            : Colors.grey[200],
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        _selectedPeriod,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: widget.isDark ? Colors.white : Colors.black87,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              Row(
                children: [
                  _buildScrollPicker<int>(
                    title: 'HOUR',
                    items: hours12,
                    selectedValue: _selectedHour,
                    controller: _hourController,
                    onChanged: (v) => setState(() => _selectedHour = v),
                  ),
                  const SizedBox(width: 12),
                  _buildScrollPicker<int>(
                    title: 'MINUTE',
                    items: minutes,
                    selectedValue: _selectedMinute,
                    controller: _minuteController,
                    onChanged: (v) => setState(() => _selectedMinute = v),
                  ),
                  const SizedBox(width: 12),
                  _buildScrollPicker<String>(
                    title: 'PERIOD',
                    items: periods,
                    selectedValue: _selectedPeriod,
                    controller: _periodController,
                    onChanged: (v) => setState(() => _selectedPeriod = v),
                  ),
                ],
              ),
              const SizedBox(height: 24),
              Row(
                children: [
                  Expanded(
                    child: TextButton(
                      onPressed: _cancelTime,
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        foregroundColor: widget.isDark
                            ? Colors.white60
                            : Colors.black87,
                      ),
                      child: const Text('Cancel'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: _confirmTime,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.primary,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                      child: const Text(
                        'OK',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildScrollPicker<T>({
    required String title,
    required List<T> items,
    required T selectedValue,
    required FixedExtentScrollController controller,
    required ValueChanged<T> onChanged,
  }) {
    return Expanded(
      child: Column(
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 12,
              color: widget.isDark ? Colors.white60 : Colors.grey,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Container(
            height: 150,
            decoration: BoxDecoration(
              border: Border.all(
                color: widget.isDark ? Colors.grey[700]! : Colors.grey[300]!,
              ),
              borderRadius: BorderRadius.circular(12),
            ),
            child: ListWheelScrollView.useDelegate(
              controller: controller,
              itemExtent: 40,
              physics: const FixedExtentScrollPhysics(),
              onSelectedItemChanged: (newIndex) {
                if (newIndex >= 0 && newIndex < items.length) {
                  onChanged(items[newIndex]);
                }
              },
              childDelegate: ListWheelChildBuilderDelegate(
                builder: (context, i) {
                  if (i < 0 || i >= items.length) return null;
                  final item = items[i];
                  final isSelected = item == selectedValue;
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => controller.animateToItem(
                      i,
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOut,
                    ),
                    child: Container(
                      alignment: Alignment.center,
                      child: Text(
                        item.toString(),
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: isSelected
                              ? FontWeight.bold
                              : FontWeight.normal,
                          color: isSelected
                              ? AppTheme.primary
                              : (widget.isDark
                                    ? Colors.white70
                                    : Colors.grey[800]),
                        ),
                      ),
                    ),
                  );
                },
                childCount: items.length,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
