// Barber Appointments Screen (mobile + web)
// Barber can: START / END / PAY / BILL / SERVICES / NO-SHOW / CANCEL
//  - the list refreshes itself every minute (and by pull-down)
//  - PAY on pending/confirmed  -> only marks paid (stays pending)
//  - PAY on in_progress        -> paid + ended (goes to Complete)
//  - once paid, PAY becomes BILL (download bill PDF)
//  - Pending / All show the DAY in real order: appointments, breaks, leave
//    and the end of work (with their buttons)
//  - bookings of earlier days that were never closed are listed on top
//  - the header (date bar / stats / tabs) scrolls together with the tiles:
//    the whole screen scrolls on mobile; on web the scrollbar is always
//    visible at the far-right edge of the screen
//  - tiles: 1 per row on phones, up to 3 per row on web, all equal size
// Cards / buttons / dialogs: widgets/appointment_ui.dart and
// widgets/day_timeline_ui.dart

import 'package:flutter/material.dart';
import 'package:flutter_application_1/widgets/appointment_ui.dart';
import 'package:flutter_application_1/widgets/day_timeline_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../extensions/context_extensions.dart';
import '../../services/currency_service.dart';
import '../../services/timezone_service.dart';
import '../../theme/app_theme.dart';

class BarberAppointmentsScreen extends StatefulWidget {
  const BarberAppointmentsScreen({super.key});

  @override
  State<BarberAppointmentsScreen> createState() =>
      _BarberAppointmentsScreenState();
}

class _BarberAppointmentsScreenState extends State<BarberAppointmentsScreen>
    with
        SingleTickerProviderStateMixin,
        ApptAutoRefresh<BarberAppointmentsScreen> {
  static const String _kDefaultTz = 'Asia/Colombo';

  // max content width on web (header + tiles are centered inside this)
  static const double _kMaxContentWidth = 1300;

  final supabase = Supabase.instance.client;
  final CurrencyService _currencyService = CurrencyService.instance;

  late TabController _tabController;

  List<Appt> _all = [];
  List<Appt> _filtered = []; // what the list shows (cards of the open tab)
  List<DayTimeline> _days = []; // one per salon of this barber
  List<Map> _unclosed = []; // earlier days, not closed
  Map<int, String> _salons = {}; // salon id -> name
  ApptCounts _counts = ApptCounts.from(const []);

  bool _loading = true;
  bool _busy = false;
  bool _barberActive = true;
  String? _error;
  int _loadSeq = 0; // only the newest load may change the screen
  String _barberName = '';

  String _salonTimezone = _kDefaultTz;
  String _userTimezone = '';
  String _currencyCode = '';
  DateTime _selectedDate = DateTime.now();

  bool get _isDark => context.isDarkMode;
  bool get _isWeb => MediaQuery.sizeOf(context).width > 800;

  DateTime get _salonNow {
    try {
      return TimezoneService.getNowInTimezone(_salonTimezone);
    } catch (_) {
      return DateTime.now();
    }
  }

  DateTime get _salonToday {
    final n = _salonNow;
    return DateTime(n.year, n.month, n.day);
  }

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 5, vsync: this);
    _tabController.addListener(() {
      if (mounted && !_tabController.indexIsChanging) {
        setState(() => _filtered = _visible(_all, _days));
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _init();
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  // ============================================================
  // INIT
  // ============================================================
  Future<void> _init() async {
    await _loadSalonTimezone();
    try {
      _userTimezone = TimezoneService.getCurrentTimezone();
    } catch (_) {}
    if (_userTimezone.isEmpty) _userTimezone = _kDefaultTz;
    if (!mounted) return;
    setState(() => _selectedDate = _salonToday);
    await _checkStatusAndLoad();
  }

  Future<void> _loadSalonTimezone() async {
    _salonTimezone = _kDefaultTz;
    try {
      final user = supabase.auth.currentUser;
      if (user == null) return;
      final sb = await supabase
          .from('salon_barbers')
          .select('salon_id, salons ( name )')
          .eq('barber_id', user.id)
          .eq('status', 'active');
      if (!mounted || sb.isEmpty) return;
      _salons = {
        for (final r in sb)
          if (_asInt(r['salon_id']) != null)
            _asInt(r['salon_id'])!:
                ((r['salons'] as Map?)?['name']?.toString()) ?? '',
      };
      final salonId = _asInt(sb.first['salon_id']);
      if (salonId == null) return;
      final r = await supabase
          .from('salons')
          .select('timezone, currency_code')
          .eq('id', salonId)
          .maybeSingle();
      if (r == null) return;
      final tz = r['timezone'] as String?;
      if (tz != null && tz.isNotEmpty) _salonTimezone = tz;
      final c = r['currency_code'] as String?;
      if (c != null && c.isNotEmpty) _currencyCode = c;
    } catch (e) {
      debugPrint('❌ salon timezone: $e');
    }
  }

  // ============================================================
  // BARBER STATUS CHECK
  // ============================================================
  Future<bool> _checkBarberActive() async {
    try {
      final user = supabase.auth.currentUser;
      if (user == null) return false;
      final r = await supabase
          .from('user_roles')
          .select('status, roles!inner (name)')
          .eq('user_id', user.id)
          .eq('roles.name', 'barber')
          .maybeSingle();
      return r != null && r['status'] == 'active';
    } catch (_) {
      return false;
    }
  }

  void _fail(String msg) {
    setState(() {
      _error = msg;
      _loading = false;
      _barberActive = false;
    });
  }

  Future<void> _checkStatusAndLoad() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final user = supabase.auth.currentUser;
      if (user == null) {
        setState(() {
          _error = 'Please login to continue';
          _loading = false;
        });
        return;
      }

      final role = await supabase
          .from('user_roles')
          .select('status, roles!inner (name)')
          .eq('user_id', user.id)
          .eq('roles.name', 'barber')
          .maybeSingle();
      if (!mounted) return;

      if (role == null) {
        _fail('Employee profile not found. Please contact support.');
        return;
      }
      final st = role['status'] as String? ?? 'active';
      if (st != 'active') {
        _fail(
          'Your employee account is ${st == 'inactive'
              ? 'deactivated'
              : st == 'scheduled_for_deletion'
              ? 'scheduled for deletion'
              : st == 'deleted'
              ? 'deleted'
              : 'not active'}. Please contact support.',
        );
        return;
      }

      final p = await supabase
          .from('profiles')
          .select('is_active, is_blocked, full_name')
          .eq('id', user.id)
          .maybeSingle();
      if (!mounted) return;

      if (p != null) {
        _barberName = (p['full_name'] as String?) ?? '';
        if (p['is_blocked'] == true) {
          _fail('Your account has been blocked. Please contact support.');
          return;
        }
        if (p['is_active'] == false) {
          _fail('Your profile is inactive. Please contact support.');
          return;
        }
      }

      _barberActive = true;
      await _loadAppointments(showSpinner: true);
    } catch (e) {
      debugPrint('Error loading data: $e');
      if (mounted) {
        _fail(
          'Could not load your appointments. Please check your connection and try again.',
        );
      }
    }
  }

  // ============================================================
  // LOAD + NORMALIZE
  // ============================================================
  String get _dateString => DateFormat('yyyy-MM-dd').format(_selectedDate);

  String get _dateDisplay {
    final today = _salonToday;
    final sel = DateTime(
      _selectedDate.year,
      _selectedDate.month,
      _selectedDate.day,
    );
    final f = DateFormat('MMM dd, yyyy').format(sel);
    if (sel == today) return 'Today, $f';
    if (sel == today.add(const Duration(days: 1))) return 'Tomorrow, $f';
    if (sel == today.subtract(const Duration(days: 1))) return 'Yesterday, $f';
    return DateFormat('EEEE, MMM dd, yyyy').format(sel);
  }

  @override
  Future<void> autoRefresh() async {
    if (_loading || _busy || !_barberActive || _error != null) return;
    await _loadAppointments(silent: true);
  }

  Future<void> _loadAppointments({
    bool showSpinner = false,
    bool silent = false,
  }) async {
    if (!mounted) return;
    final seq = ++_loadSeq;
    if (showSpinner) setState(() => _loading = true);
    try {
      final user = supabase.auth.currentUser;
      if (user == null) {
        setState(() => _error = 'Please login to continue');
        return;
      }

      final res = await supabase
          .from('appointments')
          .select('''
            id, booking_number, customer_id, barber_id, salon_id,
            appointment_date, start_time, end_time, status,
            price, paid_amount, original_price, discount_amount,
            extra_charge, extra_charge_note, offer_id, currency_code,
            is_vip, is_started, is_completed,
            queue_number, queue_token, regular_queue_number,
            vip_queue_number, queue_position,
            estimated_start_time, estimated_end_time, passed_at,
            child_name, notes, travel_time_minutes,
            payment_status, payment_paid_at, payment_note, created_at,
            profiles!appointments_customer_id_fkey (
              id, full_name, avatar_url, phone, email, is_active, is_blocked
            ),
            salons ( id, name, currency_code, currency_symbol, timezone ),
            appointment_services (
              id, service_id, variant_id, service_name, variant_label,
              duration, original_price, discount_amount, final_price,
              offer_id, added_by, added_at,
              offers ( id, title )
            )
          ''')
          .eq('barber_id', user.id)
          .eq('appointment_date', _dateString)
          .order('start_time', ascending: true);
      if (!mounted || seq != _loadSeq) return;

      final list = [for (final a in res) _normalize(a)];
      await applyApptServerFlags(list);

      // the day plan of every salon this barber works in
      final salons = <int, String>{
        ..._salons,
        for (final a in list)
          if (_asInt(a['salon_id']) != null)
            _asInt(a['salon_id'])!: a['salon_name'].toString(),
      };
      final date = _dateString;
      final loaded = await Future.wait([
        for (final s in salons.entries)
          DayTimeline.load(
            barberId: user.id,
            salonId: s.key,
            salonName: s.value,
            date: date,
          ),
      ]);
      final days = loaded.whereType<DayTimeline>().toList();
      for (final d in days) {
        d.markAppointments(list);
      }
      // the "earlier days" banner is secondary: keep the old one if it fails
      var unclosed = _unclosed;
      try {
        unclosed = await loadUnclosedAppointments(barberId: user.id);
      } catch (e) {
        debugPrint('Error loading unclosed appointments: $e');
      }
      if (!mounted || seq != _loadSeq) return;

      // by booked time, in the salon's clock
      list.sort((a, b) {
        final am = (a['start_min'] as num?) ?? 9999;
        final bm = (b['start_min'] as num?) ?? 9999;
        if (am != bm) return am.compareTo(bm);
        return '${a['start_time']}'.compareTo('${b['start_time']}');
      });

      setState(() {
        _all = list;
        _days = days;
        _unclosed = unclosed;
        _counts = ApptCounts.from(list);
        _filtered = _visible(list, days);
        _error = null;
      });
    } catch (e) {
      debugPrint('Error loading appointments: $e');
      if (mounted && !silent && seq == _loadSeq) {
        if (showSpinner || _all.isEmpty) {
          // never leave another day's list under the new date
          setState(() {
            _all = [];
            _filtered = [];
            _days = [];
            _counts = ApptCounts.from(const []);
            _error =
                'Could not load appointments. Please check your connection and try again.';
          });
        } else {
          // pull-to-refresh failed: keep the list, keep auto refresh alive
          _snack('Could not refresh. Showing previous data.');
        }
      }
    } finally {
      if (mounted && _loading && seq == _loadSeq) {
        setState(() => _loading = false);
      }
    }
  }

  List<Appt> _visible(List<Appt> list, List<DayTimeline> days) {
    final tab = _tabController.index;
    return buildDayEntries(filterAppts(list, tab), days, tab);
  }

  int? _asInt(dynamic v) {
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v);
    return null;
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating),
    );
  }

  String _fmt(String? t, DateTime d, String tz) {
    if (t == null || t.isEmpty) return '';
    try {
      return TimezoneService.utcToLocalTimeForDateWithTimezone(t, d, tz);
    } catch (_) {
      return t.length >= 5 ? t.substring(0, 5) : t;
    }
  }

  Appt _normalize(Map<String, dynamic> apt) {
    final customer = apt['profiles'] as Map?;
    final salon = apt['salons'] as Map?;
    final tzRaw = salon?['timezone'] as String?;
    final tz = (tzRaw != null && tzRaw.isNotEmpty) ? tzRaw : _kDefaultTz;

    DateTime date;
    try {
      date = DateTime.parse(apt['appointment_date'] as String);
    } catch (_) {
      date = _selectedDate;
    }

    final code =
        (salon?['currency_code'] as String?) ??
        (apt['currency_code'] as String?) ??
        (_currencyCode.isNotEmpty ? _currencyCode : 'LKR');

    double servicesTotal = 0, totalDiscount = 0;
    final services = <Map<String, dynamic>>[];
    final rawServices = apt['appointment_services'];
    for (final s
        in rawServices is List ? rawServices.whereType<Map>() : const <Map>[]) {
      final offer = s['offers'] as Map?;
      final orig = (s['original_price'] as num?)?.toDouble() ?? 0.0;
      final disc = (s['discount_amount'] as num?)?.toDouble() ?? 0.0;
      servicesTotal += orig;
      totalDiscount += disc;
      services.add({
        'id': s['id'],
        'appointment_service_id': s['id'],
        'service_id': s['service_id'],
        'service_name': s['service_name'] ?? 'Service',
        'variant_id': s['variant_id'],
        'variant_label': s['variant_label'],
        'duration': (s['duration'] as num?)?.toInt() ?? 30,
        'original_price': orig,
        'discount_amount': disc,
        'final_price': (s['final_price'] as num?)?.toDouble() ?? 0.0,
        'offer_id': s['offer_id'],
        'offer_title': offer?['title'],
        'added_by': s['added_by'],
        'added_at': s['added_at'],
      });
    }

    final extra = (apt['extra_charge'] as num?)?.toDouble() ?? 0.0;
    final price =
        (apt['price'] as num?)?.toDouble() ??
        (servicesTotal - totalDiscount + extra);

    final ls = _fmt(apt['start_time'] as String?, date, tz);
    final le = _fmt(apt['end_time'] as String?, date, tz);
    final est = _fmt(
      apptUtcClock(apt['estimated_start_time'] as String?),
      date,
      tz,
    );
    final estEnd = _fmt(
      apptUtcClock(apt['estimated_end_time'] as String?),
      date,
      tz,
    );

    String userTime = '';
    if (_userTimezone.isNotEmpty && _userTimezone != tz) {
      final us = _fmt(apt['start_time'] as String?, date, _userTimezone);
      final ue = _fmt(apt['end_time'] as String?, date, _userTimezone);
      if (us.isNotEmpty && ue.isNotEmpty) userTime = '$us - $ue';
    }

    final custActive =
        customer != null &&
        customer['is_active'] != false &&
        customer['is_blocked'] != true;

    return {
      'id': apt['id'],
      'booking_number': apt['booking_number'] ?? 'N/A',
      'customer_id': apt['customer_id'],
      'customer_name':
          customer?['full_name'] ??
          (apt['customer_id'] != null
              ? 'Deleted Customer'
              : 'Walk-in Customer'),
      'customer_phone': customer?['phone'] ?? '',
      'customer_email': customer?['email'] ?? '',
      'customer_avatar': customer?['avatar_url'],
      'customer_active': apt['customer_id'] == null ? true : custActive,
      'barber_id': apt['barber_id'],
      'barber_name': _barberName,
      'salon_id': apt['salon_id'],
      'salon_name': salon?['name'] ?? 'Business',
      'timezone': tz,
      'currency_code': code,
      'symbol': _currencyService.getSymbol(code),
      'services': services,
      'services_total': servicesTotal,
      'total_discount': totalDiscount,
      'discount_amount': totalDiscount,
      'extra_charge': extra,
      'extra_charge_note': apt['extra_charge_note'],
      'offer_id': apt['offer_id'],
      'price': price,
      'paid_amount': (apt['paid_amount'] as num?)?.toDouble() ?? 0.0,
      'payment_status': apt['payment_status'] ?? 'unpaid',
      'payment_paid_at': apt['payment_paid_at'],
      'payment_note': apt['payment_note'],
      'status': apt['status'] ?? 'pending',
      'is_vip': apt['is_vip'] == true,
      'is_started': apt['is_started'] ?? false,
      'is_completed': apt['is_completed'] ?? false,
      'regular_queue_number': apt['regular_queue_number'],
      'vip_queue_number': apt['vip_queue_number'],
      'queue_position': apt['queue_position'],
      'queue_token': apt['queue_token'],
      'child_name': apt['child_name'],
      'notes': apt['notes'],
      'travel_time_minutes': apt['travel_time_minutes'],
      'appointment_date': apt['appointment_date'],
      'display_date': DateFormat('MMM dd, yyyy').format(date),
      'start_time': apt['start_time'],
      'end_time': apt['end_time'],
      'local_start_time': ls,
      'local_end_time': le,
      'user_time': userTime,
      'passed_at': apt['passed_at'],
      'est_display': est,
      'est_end_display': estEnd,
      'duration': services.fold<int>(0, (a, s) => a + (s['duration'] as int)),
    };
  }

  // ============================================================
  // ACTIONS (all guarded: an inactive barber can not act)
  // ============================================================
  Future<void> _run(Future<bool> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final changed = await action();
      if (changed && mounted) await _loadAppointments();
    } catch (e) {
      debugPrint('Appointment action failed: $e');
      _snack('Something went wrong. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  ApptHandlers _handlers(Appt a) => ApptHandlers(
    onStart: () => _run(
      () => ApptActions.start(
        context,
        a,
        isDark: _isDark,
        guard: _checkBarberActive,
      ),
    ),
    onEnd: () => _run(
      () => ApptActions.end(
        context,
        a,
        isDark: _isDark,
        guard: _checkBarberActive,
      ),
    ),
    onPay: () => _run(
      () => ApptActions.pay(
        context,
        a,
        isDark: _isDark,
        guard: _checkBarberActive,
      ),
    ),
    onBill: () => ApptActions.bill(context, a),
    onServices: () => _run(
      () => ApptActions.editServices(context, a, guard: _checkBarberActive),
    ),
    onNoShow: () => _run(
      () => ApptActions.noShow(
        context,
        a,
        isDark: _isDark,
        guard: _checkBarberActive,
      ),
    ),
    onCancel: () => _run(
      () => ApptActions.cancel(
        context,
        a,
        isDark: _isDark,
        role: 'barber',
        guard: _checkBarberActive,
      ),
    ),
    onReturn: () => _run(
      () => ApptActions.returnToQueue(
        context,
        a,
        isDark: _isDark,
        guard: _checkBarberActive,
      ),
    ),
  );

  // ---------------- break / leave / end of work ----------------
  Appt? _byId(int id) {
    for (final a in _all) {
      if (a['id'] == id) return a;
    }
    return null;
  }

  /// A break / leave card or the end-of-work card.
  Widget _dayCard(Appt entry, bool dark) {
    final day = entry['_day'] as DayTimeline;
    final block = entry['_block'] as DayBlock?;
    if (block == null) {
      return DayWorkCard(
        day: day,
        isDark: dark,
        busy: _busy,
        showSalon: _days.length > 1,
        onExtend: () => _run(
          () => DayActions.extend(
            context,
            day,
            isDark: _isDark,
            guard: _checkBarberActive,
          ),
        ),
      );
    }
    return DayBlockCard(
      day: day,
      block: block,
      isDark: dark,
      busy: _busy,
      showSalon: _days.length > 1,
      bookingNumber: (id) => _byId(id)?['booking_number']?.toString(),
      onAction: (action) => _run(
        () => DayActions.block(
          context,
          day,
          block,
          action,
          isDark: _isDark,
          guard: _checkBarberActive,
        ),
      ),
      onNoShow: (id) {
        final a = _byId(id);
        if (a != null) _handlers(a).onNoShow();
      },
    );
  }

  // ============================================================
  // DATE
  // ============================================================
  Future<void> _pickDate() async {
    final today = _salonToday;
    final firstDate = DateTime(today.year, today.month, today.day - 90);
    // VIP bookings can be set up to a year ahead
    final lastDate = DateTime(today.year, today.month, today.day + 365);

    // initialDate must be inside [firstDate, lastDate] or the picker asserts
    var initial = DateTime(
      _selectedDate.year,
      _selectedDate.month,
      _selectedDate.day,
    );
    if (initial.isBefore(firstDate)) initial = firstDate;
    if (initial.isAfter(lastDate)) initial = lastDate;

    final p = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: firstDate,
      lastDate: lastDate,
    );
    if (p != null && mounted) {
      setState(() => _selectedDate = p);
      _loadAppointments(showSpinner: true);
    }
  }

  void _shiftDate(int days) {
    setState(
      () => _selectedDate = DateTime(
        _selectedDate.year,
        _selectedDate.month,
        _selectedDate.day + days,
      ),
    );
    _loadAppointments(showSpinner: true);
  }

  void _goToday() {
    setState(() => _selectedDate = _salonToday);
    _loadAppointments(showSpinner: true);
  }

  // ============================================================
  // BUILD
  // ============================================================
  @override
  Widget build(BuildContext context) {
    final dark = _isDark;
    return Scaffold(
      backgroundColor: dark ? const Color(0xFF121212) : Colors.grey[100],
      appBar: AppBar(
        backgroundColor: AppTheme.primary,
        foregroundColor: Colors.white,
        elevation: 0,
        centerTitle: _isWeb,
        automaticallyImplyLeading: false,
        // ✅ back arrow with an explicit white color (the theme was hiding it)
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.white),
          tooltip: 'Back',
          onPressed: () => Navigator.maybePop(context),
        ),
        title: const Text(
          'My Appointments',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        // ✅ refresh button removed (auto refresh + pull-down still work)
      ),
      body: SafeArea(
        child: _loading
            ? Center(child: CircularProgressIndicator(color: AppTheme.primary))
            : (_error != null && _all.isEmpty)
            ? Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  ApptMessageView(
                    icon: Icons.error_outline,
                    message: _error!,
                    isDark: dark,
                    buttonText: 'Retry',
                    onPressed: _init,
                  ),
                  if (!_barberActive)
                    TextButton(
                      onPressed: () => context.go('/login'),
                      child: const Text('Go to Login'),
                    ),
                ],
              )
            : _content(dark),
      ),
    );
  }

  /// Date bar / stats / tabs. Scrolls together with the tiles.
  /// Centered (max 1300) inside the full-width scroll view.
  Widget _header(bool dark, double side) {
    return Padding(
      padding: EdgeInsets.fromLTRB(side, 12, side, 0),
      child: Column(
        children: [
          _dateBar(dark),
          const SizedBox(height: 10),
          if (_unclosed.isNotEmpty) ...[
            UnclosedBanner(
              count: _unclosed.length,
              isDark: dark,
              onTap: () => _run(
                () => showUnclosedSheet(
                  context,
                  items: _unclosed,
                  isDark: _isDark,
                  guard: _checkBarberActive,
                ),
              ),
            ),
            const SizedBox(height: 10),
          ],
          ApptStatsRow(
            counts: _counts,
            isDark: dark,
            onTap: (i) => _tabController.animateTo(i),
          ),
          const SizedBox(height: 10),
          buildApptTabBar(_tabController, _counts, dark),
          const SizedBox(height: 6),
        ],
      ),
    );
  }

  Widget _content(bool dark) {
    // ONE scroll view: header + tiles. The list builds the grid itself
    // (equal width + height tiles, up to 3 per row on web), so the
    // card builder returns the bare tile.
    return ApptList(
      header: _header(dark, _isWeb ? 20.0 : 12.0),
      maxContentWidth: _kMaxContentWidth,
      items: _filtered,
      isDark: dark,
      onRefresh: _loadAppointments,
      emptyText: _emptyText(),
      emptySub: 'for $_dateDisplay',
      cardBuilder: (a) => isDayEntry(a)
          ? _dayCard(a, dark)
          : ApptCard(
              apt: a,
              isDark: dark,
              busy: _busy,
              showBarber: false,
              h: _handlers(a),
              onTap: () => showApptDetails(
                context,
                apt: a,
                isDark: dark,
                busy: _busy,
                showBarber: false,
                h: _handlers(a),
              ),
            ),
    );
  }

  String _emptyText() {
    switch (_tabController.index) {
      case 0:
        return 'No pending appointments';
      case 1:
        return 'No pending payments';
      case 2:
        return 'No completed appointments';
      case 3:
        return 'No cancelled appointments';
      default:
        return 'No appointments found';
    }
  }

  Widget _dateBar(bool dark) {
    final isToday =
        DateTime(_selectedDate.year, _selectedDate.month, _selectedDate.day) ==
        _salonToday;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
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
        children: [
          IconButton(
            tooltip: 'Previous day',
            icon: const Icon(Icons.chevron_left),
            onPressed: () => _shiftDate(-1),
          ),
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: _pickDate,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.edit_calendar,
                      size: 18,
                      color: AppTheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        _dateDisplay,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: dark ? Colors.white : Colors.black87,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (!isToday)
            TextButton(onPressed: _goToday, child: const Text('Today')),
          IconButton(
            tooltip: 'Next day',
            icon: const Icon(Icons.chevron_right),
            onPressed: () => _shiftDate(1),
          ),
        ],
      ),
    );
  }
}
