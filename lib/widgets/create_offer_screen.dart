import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter_application_1/alertBox/time_picker_dialog.dart';
import 'package:flutter_application_1/theme/app_theme.dart';
import '../../services/currency_service.dart';
import '../../services/timezone_service.dart';
import '../../extensions/context_extensions.dart';

// ====================================================================
// CREATE / EDIT OFFER SCREEN — step-by-step wizard
//
// BACK BUTTON (browser / phone / app bar arrow)
//   • Step 2, 3, 4 → goes to the PREVIOUS step (data is kept)
//   • Step 1 + something typed / changed → asks "Discard ...?" first
//   • Step 1 + nothing changed → leaves the screen directly
//   • Never leaves while the offer is being saved
//
// WHAT THE OFFER DATES MEAN (decided by the offer type, same as the DB
// functions offer_dates_ok / offer_time_ok):
//   • Time Window (Happy Hour) → APPOINTMENT dates; the appointment must
//                                START inside the hours (overnight allowed)
//   • Book Now                 → BOOKING dates (appointment can be any day)
//   • Advance Booking          → BOOKING dates + appointment X+ days ahead
//
// TIME MODEL
//   • offers.valid_from / valid_to are plain SALON-local dates (no timezone
//     maths: date-only values, built with y/m/d arithmetic, never Duration,
//     because a day is 23 / 25 hours on a DST change).
//   • offers.valid_from_time / valid_to_time are SALON-local wall-clock
//     times (HH:mm:00).
//   • The salon's timezone must really be known (the salon row, or the one
//     the caller passed). A guessed timezone would put "today" and the
//     default dates on the wrong day, so the screen shows an error with
//     Retry instead.
//
// DATABASE RULES THIS SCREEN FOLLOWS
//   • offers_time_window_check : hours only for appointment_time
//   • offers_advance_days_check: min_advance_days only for advance_booking
//   • RLS offers_owner         : manage_offers + a Silver+ plan
//   • booking_window_days()    : an active advance offer opens the salon's
//                                booking calendar up to X + 14 days ahead
//                                for EVERYBODY (warned on the Validity step)
//
// Selection rules:
//   • Variant ☑           → ඒ variant එකට විතරයි (variant_id = X)
//   • Service ☑ (full)    → හැම variant එකටම (variant_id = NULL)
//   • Service ▣ (partial) → සමහර variants
// ====================================================================

/// date-only value
DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

/// date + n days WITHOUT Duration (DST safe)
DateTime _addDays(DateTime d, int n) => DateTime(d.year, d.month, d.day + n);

/// 'yyyy-MM-dd' of a plain date (what offers.valid_from / valid_to hold)
String _dateKey(DateTime d) {
  return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

/// a database date ('2026-03-03') as a plain date
DateTime _dateFromDb(String s) {
  final d = DateTime.parse(s);
  return DateTime(d.year, d.month, d.day);
}

/// number of days from [a] to [b] including both (DST safe)
int _daysInclusive(DateTime a, DateTime b) {
  final ua = DateTime.utc(a.year, a.month, a.day);
  final ub = DateTime.utc(b.year, b.month, b.day);
  return ub.difference(ua).inDays + 1;
}

class CreateOfferScreen extends StatefulWidget {
  final int salonId;
  final String salonName;
  final String currencyCode;
  // Salon timezone (optional - will be loaded from DB if not provided)
  final String? salonTimezone;
  final Map<String, dynamic>? editingOffer;

  const CreateOfferScreen({
    super.key,
    required this.salonId,
    required this.salonName,
    required this.currencyCode,
    this.salonTimezone,
    this.editingOffer,
  });

  @override
  State<CreateOfferScreen> createState() => _CreateOfferScreenState();
}

/// Selection state for service + variant-level offers.
class _ServiceSelection {
  final Set<int> allVariantServices = {};
  final Set<int> variantIds = {};
  final Map<int, List<int>> serviceVariantIds = {};
  final Map<int, List<int>> servicePricedVariantIds = {};

  bool isServiceFullySelected(int serviceId) =>
      allVariantServices.contains(serviceId);

  bool isVariantSelected(int variantId) => variantIds.contains(variantId);

  bool isServicePartial(int serviceId) {
    if (allVariantServices.contains(serviceId)) return false;
    final vars = servicePricedVariantIds[serviceId] ?? const [];
    return vars.any(variantIds.contains);
  }

  void toggleServiceAll(int serviceId, List<int> pricedVariants) {
    if (allVariantServices.contains(serviceId)) {
      allVariantServices.remove(serviceId);
      for (final v in pricedVariants) {
        variantIds.remove(v);
      }
    } else {
      allVariantServices.add(serviceId);
      for (final v in pricedVariants) {
        variantIds.remove(v);
      }
    }
  }

  void toggleVariant(int serviceId, int variantId, List<int> pricedVariants) {
    if (allVariantServices.contains(serviceId)) {
      allVariantServices.remove(serviceId);
      for (final v in pricedVariants) {
        if (v != variantId) variantIds.add(v);
      }
      variantIds.remove(variantId);
    } else {
      if (variantIds.contains(variantId)) {
        variantIds.remove(variantId);
      } else {
        variantIds.add(variantId);
      }

      if (pricedVariants.isNotEmpty &&
          pricedVariants.every(variantIds.contains)) {
        allVariantServices.add(serviceId);
        for (final v in pricedVariants) {
          variantIds.remove(v);
        }
      }
    }
  }

  bool get isEmpty => allVariantServices.isEmpty && variantIds.isEmpty;

  void clear() {
    allVariantServices.clear();
    variantIds.clear();
  }
}

class _CreateOfferScreenState extends State<CreateOfferScreen> {
  static const String _kDefaultSalonTimezone = 'Asia/Colombo';
  static const int _kTitleMax = 80;
  static const int _kDescriptionMax = 300;

  final supabase = Supabase.instance.client;
  final CurrencyService _currencyService = CurrencyService.instance;

  // ==================== STEP MANAGEMENT ====================
  int _currentStep = 0;
  int _furthestStep = 0;
  static const int _totalSteps = 4;

  final _detailsFormKey = GlobalKey<FormState>();
  final _limitsFormKey = GlobalKey<FormState>();

  // Controllers
  late TextEditingController _titleController;
  late TextEditingController _descriptionController;
  late TextEditingController _discountValueController;
  late TextEditingController _pointsRequiredController;
  late TextEditingController _usageLimitController;
  late TextEditingController _minAdvanceDaysController;

  // Form state
  String _discountType = 'percentage';
  String _offerTriggerType = 'appointment_time';

  // plain salon-local dates (date-only values)
  DateTime _validFrom = _dateOnly(DateTime.now());
  DateTime _validTo = _addDays(_dateOnly(DateTime.now()), 30);
  bool _sendNotification = true;

  // Time range (only for appointment_time)
  bool _hasTimeRestriction = false;
  TimeOfDay? _validFromTime;
  TimeOfDay? _validToTime;

  // Min advance days (only for advance_booking)
  int _minAdvanceDays = 30;

  // Selection
  final _ServiceSelection _selection = _ServiceSelection();
  List<Map<String, dynamic>> _availableServices = [];
  List<Map<String, dynamic>> _serviceMenuTree = [];
  bool _isLoadingServices = false;

  // variant metadata
  final Map<int, Map<String, dynamic>> _variantMeta = {};

  // The services / variants of the offer being edited, read from the DATABASE
  // (the list screen's map may not carry them: an empty list would be read as
  // "all services" and silently widen the offer).
  List<dynamic>? _editOfferServices;
  bool _editReloaded = false;

  // Salon timezone (loaded from the DB)
  String? _dbSalonTimezone;
  bool _isLoadingTimezone = false;
  bool _tzLoadFailed = false;

  // Does the salon's plan include offers? (null = not known yet)
  bool? _offersAllowed;

  bool _isSaving = false;
  bool _saved = false;

  // ==================== BACK BUTTON ====================
  bool _isDiscardDialogOpen = false;
  // how the form looked when everything finished loading (null = not yet)
  String? _initialSnapshot;

  bool get _isEditing => widget.editingOffer != null;

  /// true when EVERY service (with a price) is fully selected. Then the offer
  /// is saved with NO offer_services rows = "all services", so services you
  /// add later are included automatically.
  bool get _selectionCoversAll {
    if (_selection.variantIds.isNotEmpty) return false;
    bool any = false;
    for (final e in _selection.servicePricedVariantIds.entries) {
      if (e.value.isEmpty) continue;
      if (!_selection.allVariantServices.contains(e.key)) return false;
      any = true;
    }
    return any;
  }

  bool get _isOvernightWindow {
    if (_validFromTime == null || _validToTime == null) return false;
    return _validToTime!.hour * 60 + _validToTime!.minute <
        _validFromTime!.hour * 60 + _validFromTime!.minute;
  }

  bool get _isDark => context.isDarkMode;
  bool get _isWeb => context.isWeb;

  Color get _textColor => _isDark ? Colors.white : Colors.black87;
  Color get _subTextColor => _isDark ? Colors.white60 : Colors.grey[600]!;
  Color get _cardBg => _isDark ? const Color(0xFF1E1E1E) : Colors.white;
  Color get _fieldFill => _isDark ? const Color(0xFF2A2A2A) : Colors.white;
  Color get _borderColor => _isDark ? Colors.grey[700]! : Colors.grey[300]!;

  String get _salonCurrencySymbol =>
      _currencyService.getSymbol(widget.currencyCode);

  bool get _currencyUsesDecimals =>
      _currencyService.getInfo(widget.currencyCode).decimals > 0;

  // ============================================
  // ✅ BACK BUTTON HANDLING
  // ============================================

  String _fmtTod(TimeOfDay? t) => t == null ? '-' : '${t.hour}:${t.minute}';

  /// One string that describes everything the owner can change.
  /// Compared with _initialSnapshot (taken when loading finished).
  String _formSnapshot() {
    final services = _selection.allVariantServices.toList()..sort();
    final variants = _selection.variantIds.toList()..sort();
    return [
      _titleController.text.trim(),
      _descriptionController.text.trim(),
      _discountType,
      _discountValueController.text.trim(),
      _offerTriggerType,
      _dateKey(_validFrom),
      _dateKey(_validTo),
      _fmtTod(_validFromTime),
      _fmtTod(_validToTime),
      '$_minAdvanceDays',
      _pointsRequiredController.text.trim(),
      _usageLimitController.text.trim(),
      '$_sendNotification',
      services.join(','),
      variants.join(','),
    ].join('|');
  }

  /// Is there anything to lose? (false while still loading)
  bool get _hasUnsavedData {
    final initial = _initialSnapshot;
    if (initial == null) return false;
    return _formSnapshot() != initial;
  }

  Future<void> _handleBack() async {
    // never leave while the offer is being saved
    if (_isSaving) return;
    if (!mounted) return;

    // later steps: previous step, nothing is lost
    if (_currentStep > 0) {
      setState(() => _currentStep--);
      return;
    }

    // first step, nothing changed: leave directly
    if (!_hasUnsavedData) {
      Navigator.pop(context);
      return;
    }

    // first step, data entered / changed: ask first
    if (_isDiscardDialogOpen) return;
    _isDiscardDialogOpen = true;

    final isDark = _isDark;
    final discard = await showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        icon: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: Colors.orange.withValues(alpha: 0.15),
            shape: BoxShape.circle,
          ),
          child: const Icon(
            Icons.warning_amber_rounded,
            size: 36,
            color: Colors.orange,
          ),
        ),
        title: Text(
          _isEditing ? 'Discard changes?' : 'Discard this offer?',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontWeight: FontWeight.bold,
            color: isDark ? Colors.white : Colors.black87,
          ),
        ),
        content: Text(
          _isEditing
              ? 'If you go back now, the changes you made will be removed.'
              : 'If you go back now, all the details you entered will be removed.',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 14,
            color: isDark ? Colors.white70 : Colors.grey[700],
          ),
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Keep Editing'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            child: const Text('Discard'),
          ),
        ],
      ),
    );

    _isDiscardDialogOpen = false;

    if (!mounted) return;
    if (discard == true) Navigator.pop(context);
  }

  // ============================================
  // SALON TIMEZONE (never guessed)
  // ============================================

  /// the salon's timezone is known: loaded from the salon row, or passed by
  /// the caller (who read it from the salon row)
  bool get _salonTimezoneKnown =>
      _dbSalonTimezone != null ||
      (widget.salonTimezone != null && widget.salonTimezone!.isNotEmpty);

  /// the timezone could not be loaded and nothing else is known: the screen
  /// can not show "today" or default dates correctly
  bool get _tzBlocked => _tzLoadFailed && !_salonTimezoneKnown;

  /// The DB value has priority over the one passed by the caller.
  String get _effectiveSalonTimezone {
    final tz = _dbSalonTimezone ?? widget.salonTimezone;
    return (tz != null && tz.isNotEmpty) ? tz : _kDefaultSalonTimezone;
  }

  /// Salon "today" (plain date) in the salon's timezone.
  DateTime get _salonToday {
    final tz = _effectiveSalonTimezone;
    try {
      final now = TimezoneService.getNowInTimezone(tz);
      return DateTime(now.year, now.month, now.day);
    } catch (e) {
      debugPrint('❌ Error getting salon today: $e');
      final now = DateTime.now();
      return DateTime(now.year, now.month, now.day);
    }
  }

  bool get _isDifferentTimezone {
    final salonTz = _effectiveSalonTimezone;
    final userTz = TimezoneService.getCurrentTimezone();
    return salonTz.isNotEmpty && userTz.isNotEmpty && salonTz != userTz;
  }

  // ============================================
  // OFFER TYPE LABELS
  // ============================================
  static const Map<String, String> _offerTypeLabels = {
    'appointment_time': 'Time Window (Happy Hour)',
    'booking_time': 'Book Now',
    'advance_booking': 'Advance Booking',
  };

  static const Map<String, String> _offerTypeDescriptions = {
    'appointment_time':
        'Offer valid only if the appointment STARTS within the time window (e.g., 5-7 PM) on the chosen appointment dates.',
    'booking_time':
        'Offer valid for bookings made now, regardless of the appointment date.',
    'advance_booking':
        'Offer valid if the appointment is X+ days after the booking day (booked during the offer period).',
  };

  static const Map<String, IconData> _offerTypeIcons = {
    'appointment_time': Icons.access_time,
    'booking_time': Icons.flash_on,
    'advance_booking': Icons.calendar_month,
  };

  /// appointment_time: the offer dates are APPOINTMENT dates
  /// (booking_time / advance_booking: the BOOKING period)
  bool get _datesAreAppointmentDates => _offerTriggerType == 'appointment_time';

  String get _validityCardTitle =>
      _datesAreAppointmentDates ? 'Appointment Dates' : 'Booking Period';

  String get _validityStepSubtitle => _datesAreAppointmentDates
      ? 'Choose the appointment dates this offer applies to.'
      : 'Choose when customers can book with this offer.';

  String get _validityExplanation {
    switch (_offerTriggerType) {
      case 'appointment_time':
        return 'Appointments on these dates (starting inside the time window '
            'below) get the offer. Customers can book earlier.';
      case 'booking_time':
        return 'Customers who book during these dates get the offer, '
            'whatever the appointment date is.';
      case 'advance_booking':
        return 'Customers who book during these dates, with an appointment '
            '$_minAdvanceDays+ days from the booking day (any appointment '
            'date, any time of day), get the offer.';
      default:
        return '';
    }
  }

  static const List<int> _advanceDaysOptions = [7, 14, 30, 60, 90, 180];

  /// Customers can book up to 365 days ahead (booking_window_days is capped at
  /// 365 and an advance offer needs offer days + 14), so an advance offer must
  /// leave a usable window: max 300 days.
  static const int _kMaxAdvanceDays = 300;

  /// how many days ahead the salon calendar opens while this advance offer
  /// runs (the database rule: offer days + 14, never more than 365)
  int get _calendarOpensDays =>
      (_minAdvanceDays + 14 > 365) ? 365 : _minAdvanceDays + 14;

  // Time Window (Happy Hour) offers ALWAYS have a window. Default 5-7 PM.
  static const TimeOfDay _kDefaultWindowStart = TimeOfDay(hour: 17, minute: 0);
  static const TimeOfDay _kDefaultWindowEnd = TimeOfDay(hour: 19, minute: 0);

  /// Fill the form from an offer row (edit mode). Called with the map the
  /// caller passed, then again with the FULL row loaded from the DB, because
  /// the list screen's map may not contain offer_trigger_type / the time
  /// window / min_advance_days / minimum_spend.
  void _fillFromOffer(Map<String, dynamic> offer) {
    _hasTimeRestriction = false;
    _titleController.text = offer['title'] ?? '';
    _descriptionController.text = offer['description'] ?? '';
    _discountValueController.text = offer['discount_value']?.toString() ?? '';
    _pointsRequiredController.text =
        offer['points_required']?.toString() ?? '0';
    _usageLimitController.text = offer['usage_limit']?.toString() ?? '';
    _discountType = offer['discount_type'] ?? 'percentage';

    // Load offer trigger type
    _offerTriggerType =
        offer['offer_trigger_type']?.toString() ?? 'booking_time';
    _minAdvanceDays = (offer['min_advance_days'] as num?)?.toInt() ?? 30;
    _minAdvanceDaysController.text = _minAdvanceDays.toString();

    // plain salon-local dates: no timezone maths
    _validFrom = _dateFromDb(offer['valid_from'].toString());
    _validTo = _dateFromDb(offer['valid_to'].toString());

    if (_offerTriggerType == 'appointment_time' &&
        offer['valid_from_time'] != null &&
        offer['valid_to_time'] != null) {
      final fromStr = offer['valid_from_time'].toString();
      final toStr = offer['valid_to_time'].toString();
      if (fromStr.isNotEmpty && toStr.isNotEmpty) {
        _hasTimeRestriction = true;
        _validFromTime = _parseTime(fromStr);
        _validToTime = _parseTime(toStr);
      }
    }

    // Old Happy Hour offers saved without a window: show the default window
    // so the owner must confirm / change it before saving.
    if (_offerTriggerType == 'appointment_time' && !_hasTimeRestriction) {
      _hasTimeRestriction = true;
      _validFromTime = _kDefaultWindowStart;
      _validToTime = _kDefaultWindowEnd;
    }
  }

  /// Edit mode: load the complete offers row (type, window, advance days...)
  /// and its service / variant scope.
  Future<void> _reloadEditingOffer() async {
    if (_editReloaded) return;
    try {
      final row = await supabase
          .from('offers')
          .select('*, offer_services(service_id, variant_id)')
          .eq('id', widget.editingOffer!['id'] as int)
          .maybeSingle();
      if (row == null || !mounted) return;

      _editOfferServices = List<dynamic>.from(
        (row['offer_services'] as List?) ?? const [],
      );

      final full = Map<String, dynamic>.from(row)..remove('offer_services');
      // no setState here: the loader is already showing and the timezone
      // load right after rebuilds the screen once (no extra refresh)
      _fillFromOffer({...widget.editingOffer!, ...full});
      _editReloaded = true;
    } catch (e) {
      debugPrint('Could not reload the offer: $e');
    }
  }

  @override
  void initState() {
    super.initState();

    _titleController = TextEditingController();
    _descriptionController = TextEditingController();
    _discountValueController = TextEditingController();
    _pointsRequiredController = TextEditingController(text: '0');
    _usageLimitController = TextEditingController();
    _minAdvanceDaysController = TextEditingController(text: '30');

    // show the loader from the very first frame (no form -> loader -> form flash)
    _isLoadingTimezone = true;

    if (_isEditing) {
      _fillFromOffer(widget.editingOffer!);
    } else {
      // New offer: the dates are set again after the timezone loads
      // (default type is appointment_time -> the window is mandatory)
      _hasTimeRestriction = true;
      _validFromTime = _kDefaultWindowStart;
      _validToTime = _kDefaultWindowEnd;
      final today = _salonToday;
      _validFrom = today;
      _validTo = _addDays(today, 30);
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _bootstrap();
    });
  }

  @override
  void dispose() {
    _titleController.dispose();
    _descriptionController.dispose();
    _discountValueController.dispose();
    _pointsRequiredController.dispose();
    _usageLimitController.dispose();
    _minAdvanceDaysController.dispose();
    super.dispose();
  }

  /// Timezone FIRST, then the service menu + plan check. Also used by Retry.
  Future<void> _bootstrap() async {
    if (_isEditing) await _reloadEditingOffer();
    if (!mounted) return;

    await _loadSalonTimezone();
    if (!mounted || _tzBlocked) return;

    await Future.wait([_loadServiceMenuTree(), _loadOffersAllowed()]);

    // everything is loaded (dates reset, services applied): remember how the
    // form looks now, to know later if the owner changed anything
    if (mounted) _initialSnapshot = _formSnapshot();
  }

  // ============================================
  // Load salon timezone from DB
  // ============================================
  Future<void> _loadSalonTimezone() async {
    if (!mounted) return;
    setState(() {
      _isLoadingTimezone = true;
      _tzLoadFailed = false;
    });

    try {
      final r = await supabase
          .from('salons')
          .select('timezone')
          .eq('id', widget.salonId)
          .maybeSingle();

      if (!mounted) return;

      if (r == null) {
        // the salon row could not be read
        setState(() {
          _isLoadingTimezone = false;
          _tzLoadFailed = true;
        });
        return;
      }

      final tz = r['timezone']?.toString();
      // the salon row always has a timezone (the database default)
      final resolved = (tz != null && tz.isNotEmpty)
          ? tz
          : _kDefaultSalonTimezone;

      setState(() {
        _dbSalonTimezone = resolved;
        _isLoadingTimezone = false;

        // For new offers: reset the dates from the correct salon today
        if (!_isEditing) {
          final today = _salonToday;
          _validFrom = today;
          _validTo = _addDays(today, 30);
        }
      });

      debugPrint(
        '✅ DB Salon timezone loaded: $resolved (salon today: $_salonToday)',
      );
    } catch (e) {
      debugPrint('❌ Error loading salon timezone: $e');
      if (mounted) {
        setState(() {
          _isLoadingTimezone = false;
          _tzLoadFailed = true;
        });
      }
    }
  }

  /// Does the salon's plan include offers? (RLS: manage_offers + Silver+)
  Future<void> _loadOffersAllowed() async {
    try {
      final r = await supabase.rpc(
        'get_salon_capabilities',
        params: {'p_salon_id': widget.salonId},
      );
      if (r is Map && r['success'] == true) {
        final caps = r['capabilities'];
        if (caps is Map && caps['manage_offers'] is bool && mounted) {
          setState(() => _offersAllowed = caps['manage_offers'] as bool);
        }
      }
    } catch (e) {
      // not critical: the database still enforces it when saving
      debugPrint('⚠️ Could not read the salon plan: $e');
    }
  }

  TimeOfDay _parseTime(String timeStr) {
    final parts = timeStr.split(':');
    return TimeOfDay(hour: int.parse(parts[0]), minute: int.parse(parts[1]));
  }

  String _ageRangeText(int? minAge, int? maxAge) {
    if (minAge == null || maxAge == null) return '';
    if (maxAge >= 100) return '$minAge+ yrs';
    return '$minAge–$maxAge yrs';
  }

  /// A readable message for a failed save.
  String _friendlyError(Object e) {
    if (e is PostgrestException) {
      final msg = e.message.toLowerCase();
      if (e.code == '42501' || msg.contains('row-level security')) {
        return 'You are not allowed to save offers for this salon. '
            'Offers need the Silver plan or higher.';
      }
      if (e.code == '23514') {
        return 'Some offer values are not allowed. Check the dates, the time '
            'window and the advance days.';
      }
      return e.message;
    }
    return e.toString();
  }

  String _shortError(Object e) {
    final s = _friendlyError(e);
    return s.length > 140 ? s.substring(0, 140) : s;
  }

  // ============================================
  // TimeOfDay → salon-local time string
  // ============================================
  String _timeOfDayToSalonTimeString(TimeOfDay time) {
    return '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}:00';
  }

  // ============================================
  // LOAD SERVICE MENU
  // ============================================
  Future<void> _loadServiceMenuTree() async {
    if (!mounted) return;
    setState(() => _isLoadingServices = true);

    try {
      final categoriesResponse = await supabase
          .from('salon_categories')
          .select(
            'id, display_name, icon_name, color, display_order, description',
          )
          .eq('salon_id', widget.salonId)
          .eq('is_active', true)
          .order('display_order');

      final servicesResponse = await supabase
          .from('services')
          .select('id, name, description, icon_name, category_id, is_active')
          .eq('salon_id', widget.salonId)
          .eq('is_active', true)
          .order('name');

      final flatServices = List<Map<String, dynamic>>.from(servicesResponse);
      final serviceIds = flatServices.map<int>((s) => s['id'] as int).toList();

      final variantsResponse = serviceIds.isEmpty
          ? <Map<String, dynamic>>[]
          : List<Map<String, dynamic>>.from(
              await supabase
                  .from('service_variants')
                  .select(
                    'id, service_id, price, duration, salon_gender_id, salon_age_category_id, is_active',
                  )
                  .inFilter('service_id', serviceIds)
                  .eq('is_active', true),
            );

      final genderIds = variantsResponse
          .map<int?>((v) => v['salon_gender_id'] as int?)
          .whereType<int>()
          .toSet()
          .toList();
      final ageIds = variantsResponse
          .map<int?>((v) => v['salon_age_category_id'] as int?)
          .whereType<int>()
          .toSet()
          .toList();

      final Map<int, String> genderMap = {};
      if (genderIds.isNotEmpty) {
        try {
          final genders = await supabase
              .from('salon_genders')
              .select('id, display_name')
              .inFilter('id', genderIds);
          for (var g in genders) {
            genderMap[g['id'] as int] = g['display_name']?.toString() ?? '';
          }
        } catch (e) {
          debugPrint('Error loading genders: $e');
        }
      }

      final Map<int, String> ageMap = {};
      final Map<int, String> ageRangeMap = {};
      if (ageIds.isNotEmpty) {
        try {
          final ages = await supabase
              .from('salon_age_categories')
              .select('id, display_name, min_age, max_age')
              .inFilter('id', ageIds);
          for (var a in ages) {
            ageMap[a['id'] as int] = a['display_name']?.toString() ?? '';
            ageRangeMap[a['id'] as int] = _ageRangeText(
              (a['min_age'] as num?)?.toInt(),
              (a['max_age'] as num?)?.toInt(),
            );
          }
        } catch (e) {
          debugPrint('Error loading age categories: $e');
        }
      }

      final Map<int, List<Map<String, dynamic>>> variantsByService = {};
      _variantMeta.clear();
      for (var v in variantsResponse) {
        final sid = v['service_id'] as int;
        final vid = v['id'] as int;
        final genderId = v['salon_gender_id'] as int?;
        final ageId = v['salon_age_category_id'] as int?;

        final gender = genderId != null ? (genderMap[genderId] ?? '') : '';
        final age = ageId != null ? (ageMap[ageId] ?? '') : '';
        final ageRange = ageId != null ? (ageRangeMap[ageId] ?? '') : '';

        final labelParts = <String>[];
        if (gender.isNotEmpty) labelParts.add(gender);
        if (age.isNotEmpty) {
          labelParts.add(ageRange.isEmpty ? age : '$age ($ageRange)');
        }
        final label = labelParts.isEmpty ? 'Standard' : labelParts.join(' · ');

        final price = (v['price'] as num?)?.toDouble();
        final duration = (v['duration'] as num?)?.toInt();

        variantsByService.putIfAbsent(sid, () => []).add({
          'id': vid,
          'price': price,
          'duration': duration,
          'gender': gender,
          'age': age,
          'age_range': ageRange,
          'label': label,
        });

        _variantMeta[vid] = {'service_id': sid, 'price': price ?? 0};
      }

      final Map<int, List<Map<String, dynamic>>> servicesByCategory = {};
      final List<Map<String, dynamic>> uncategorized = [];
      for (final s in flatServices) {
        final sid = s['id'] as int;
        final catId = s['category_id'] as int?;
        final entry = {
          'id': sid,
          'name': s['name'] ?? 'Service',
          'description': s['description'] ?? '',
          'icon_name': s['icon_name'],
          'variants': variantsByService[sid] ?? <Map<String, dynamic>>[],
        };
        if (catId != null) {
          servicesByCategory.putIfAbsent(catId, () => []).add(entry);
        } else {
          uncategorized.add(entry);
        }
      }

      final List<Map<String, dynamic>> tree = [];
      for (final c in categoriesResponse) {
        final cid = c['id'] as int;
        final services = servicesByCategory[cid] ?? [];
        if (services.isEmpty) continue;
        tree.add({
          'id': cid,
          'display_name': c['display_name'] ?? 'Category',
          'icon_name': c['icon_name'],
          'color': c['color'],
          'description': c['description'] ?? '',
          'services': services,
        });
      }
      if (uncategorized.isNotEmpty) {
        tree.add({
          'id': null,
          'display_name': 'Other',
          'icon_name': null,
          'color': '#9E9E9E',
          'description': '',
          'services': uncategorized,
        });
      }

      for (final s in flatServices) {
        final sid = s['id'] as int;
        final variants = variantsByService[sid] ?? <Map<String, dynamic>>[];
        _selection.serviceVariantIds[sid] = variants
            .map<int>((v) => v['id'] as int)
            .toList();
        _selection.servicePricedVariantIds[sid] = variants
            .where((v) {
              final p = v['price'];
              return p != null && (p as num) > 0;
            })
            .map<int>((v) => v['id'] as int)
            .toList();
      }

      if (_isEditing) {
        _applyEditingOffer();
      }

      if (!mounted) return;
      setState(() {
        _availableServices = flatServices;
        _serviceMenuTree = tree;
        _isLoadingServices = false;
      });
    } catch (e) {
      debugPrint('Error loading service menu: $e');
      if (!mounted) return;
      setState(() => _isLoadingServices = false);
    }
  }

  /// the scope rows of the offer being edited (database copy first)
  List<dynamic> get _editScopeRows =>
      _editOfferServices ??
      (widget.editingOffer!['offer_services'] as List? ?? const []);

  void _applyEditingOffer() {
    final offerServices = _editScopeRows;
    _selection.clear();

    if (offerServices.isEmpty) {
      _selection.servicePricedVariantIds.forEach((sid, priced) {
        if (priced.isNotEmpty) _selection.allVariantServices.add(sid);
      });
      return;
    }

    for (final os in offerServices) {
      final sid = os['service_id'] as int?;
      final vid = os['variant_id'] as int?;
      if (sid == null) continue;
      if (vid == null) {
        _selection.allVariantServices.add(sid);
      } else {
        _selection.variantIds.add(vid);
      }
    }
  }

  Color _hexToMenuColor(String hex) {
    if (hex.startsWith('#')) {
      try {
        return Color(int.parse('0xFF${hex.substring(1)}'));
      } catch (_) {}
    }
    return const Color(0xFFFF6B8B);
  }

  // ============================================
  // DATE/TIME PICKERS
  // ============================================
  Widget _pickerTheme(BuildContext context, Widget? child) {
    return Theme(
      data: Theme.of(context).copyWith(
        colorScheme: Theme.of(
          context,
        ).colorScheme.copyWith(primary: AppTheme.primary),
      ),
      child: child!,
    );
  }

  Future<void> _selectDateRange() async {
    final salonToday = _salonToday;

    final validFromDay = _dateOnly(_validFrom);
    final validToDay = _dateOnly(_validTo);

    final firstDate = validFromDay.isBefore(salonToday)
        ? validFromDay
        : salonToday;
    // date arithmetic (not Duration: a day is 23 / 25 hours on a DST change)
    final farthest = _addDays(salonToday, 365);
    final lastDate = validToDay.isAfter(farthest) ? validToDay : farthest;

    final picked = await showDateRangePicker(
      context: context,
      firstDate: firstDate,
      lastDate: lastDate,
      initialDateRange: DateTimeRange(start: validFromDay, end: validToDay),
      helpText: 'Select Offer Validity Period',
      builder: _pickerTheme,
    );

    if (picked != null && mounted) {
      setState(() {
        _validFrom = _dateOnly(picked.start);
        _validTo = _dateOnly(picked.end);
      });
    }
  }

  String _formatTime(TimeOfDay t) {
    final h = t.hourOfPeriod == 0 ? 12 : t.hourOfPeriod;
    final m = t.minute.toString().padLeft(2, '0');
    final p = t.period == DayPeriod.am ? 'AM' : 'PM';
    return '$h:$m $p';
  }

  // ============================================
  // STEP VALIDATION
  // ============================================
  String? _stepError(int step) {
    switch (step) {
      case 0:
        final title = _titleController.text.trim();
        if (title.isEmpty) return 'Please enter offer title';
        if (title.length < 3) return 'Title must be at least 3 characters';
        if (_discountType != 'free_service') {
          final raw = _discountValueController.text;
          final n = double.tryParse(raw);
          if (n == null) return 'Please enter a valid discount value';
          if (n <= 0) return 'Discount must be greater than 0';
          if (_discountType == 'percentage' && n > 100) {
            return 'Percentage cannot exceed 100%';
          }
          if (_discountType == 'fixed' &&
              !_currencyUsesDecimals &&
              raw.contains('.')) {
            final decPart = raw.split('.').last;
            if (decPart.isNotEmpty && int.tryParse(decPart) != 0) {
              return '${widget.currencyCode} does not use decimals';
            }
          }
        }
        return null;
      case 1:
        if (_validTo.isBefore(_validFrom)) {
          return 'End date must be after start date';
        }
        if (!_isEditing && _validTo.isBefore(_salonToday)) {
          return 'End date cannot be in the past';
        }

        if (_offerTriggerType == 'appointment_time') {
          if (_validFromTime == null || _validToTime == null) {
            return 'Please select both start and end times';
          }
          final startMin = _validFromTime!.hour * 60 + _validFromTime!.minute;
          final endMin = _validToTime!.hour * 60 + _validToTime!.minute;
          if (endMin == startMin) {
            return 'Start and end time cannot be the same';
          }
        }

        if (_offerTriggerType == 'advance_booking') {
          final days = int.tryParse(_minAdvanceDaysController.text);
          if (days == null || days <= 0) {
            return 'Please enter valid minimum advance days';
          }
          if (days > _kMaxAdvanceDays) {
            return 'Advance days cannot be more than $_kMaxAdvanceDays';
          }
        }
        return null;
      case 2:
        if (_selection.isEmpty) {
          return 'Please select at least one service or variant';
        }
        final pts = _pointsRequiredController.text;
        if (pts.isNotEmpty) {
          final n = int.tryParse(pts);
          if (n == null || n < 0) return 'Invalid points value';
        }
        final lim = _usageLimitController.text;
        if (lim.isNotEmpty) {
          final n = int.tryParse(lim);
          if (n == null || n <= 0) return 'Usage limit must be greater than 0';
        }
        return null;
      default:
        return null;
    }
  }

  static const String _kPlanMessage =
      'Your salon\'s plan does not include offers. Upgrade to Silver or higher to save an offer.';

  /// Same redirect the owner dashboard uses. The form stays open underneath,
  /// so nothing the owner typed is lost when he comes back.
  Future<void> _openPlans() async {
    final userId = supabase.auth.currentUser?.id;
    if (userId == null) {
      _showSnackBar('Please login', Colors.orange);
      return;
    }

    await context.pushNamed(
      'subscription_plans',
      queryParameters: {'reason': 'manage_offers', 'required': 'Silver'},
      extra: {'salonId': widget.salonId, 'ownerId': userId},
    );

    // the plan may have changed while he was away
    if (mounted) await _loadOffersAllowed();
  }

  void _goNext() {
    if (_currentStep == 0) _detailsFormKey.currentState?.validate();
    if (_currentStep == 2) _limitsFormKey.currentState?.validate();

    final err = _stepError(_currentStep);
    if (err != null) {
      _showSnackBar(err, Colors.orange);
      return;
    }
    setState(() {
      _currentStep++;
      if (_currentStep > _furthestStep) _furthestStep = _currentStep;
    });
  }

  void _goToStep(int step) {
    setState(() {
      _currentStep = step;
      if (step > _furthestStep) _furthestStep = step;
    });
  }

  void _showSnackBar(String msg, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg, style: const TextStyle(color: Colors.white)),
        backgroundColor: color,
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: msg.length > 70 ? 5 : 2),
      ),
    );
  }

  // ============================================
  // SAVE OFFER
  // ============================================
  Future<void> _saveOffer() async {
    if (_isSaving || _saved) return;

    if (!_salonTimezoneKnown) {
      _showSnackBar(
        'The salon settings are not loaded. Please retry.',
        Colors.orange,
      );
      return;
    }

    for (int step = 0; step <= 2; step++) {
      final err = _stepError(step);
      if (err != null) {
        _goToStep(step);
        _showSnackBar(err, Colors.orange);
        return;
      }
    }

    // Plan check on the last step (asked again now: it may have changed)
    setState(() => _isSaving = true);
    await _loadOffersAllowed();
    if (!mounted) return;
    setState(() => _isSaving = false);

    if (_offersAllowed == false) {
      _showSnackBar(_kPlanMessage, Colors.orange);
      await _openPlans();
      return;
    }

    // Editing an offer that customers already claimed: the changes apply to
    // them too - ask the owner first.
    if (_isEditing) {
      int claimed = 0;
      try {
        final row = await supabase
            .from('offers')
            .select('used_count')
            .eq('id', widget.editingOffer!['id'] as int)
            .maybeSingle();
        claimed = (row?['used_count'] as num?)?.toInt() ?? 0;
      } catch (_) {}
      // the usage limit can not be lower than what customers already used
      final newLimit = int.tryParse(_usageLimitController.text.trim());
      if (newLimit != null && newLimit < claimed) {
        _showSnackBar(
          'Usage limit cannot be lower than $claimed (already used).',
          Colors.orange,
        );
        return;
      }
      if (claimed > 0) {
        if (!mounted) return;
        final go = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Offer already claimed'),
            content: Text(
              '$claimed customer${claimed == 1 ? '' : 's'} already claimed '
              'this offer. Your changes (dates, hours, discount, services) '
              'will apply to them too.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Update anyway'),
              ),
            ],
          ),
        );
        if (go != true) return;
      }
    }

    setState(() => _isSaving = true);

    final shouldNotify = !_isEditing && _sendNotification;
    int? createdOfferId;

    try {
      final user = supabase.auth.currentUser;
      if (user == null) throw Exception('Please login');

      String? validFromTimeStr;
      String? validToTimeStr;
      if (_offerTriggerType == 'appointment_time' &&
          _validFromTime != null &&
          _validToTime != null) {
        validFromTimeStr = _timeOfDayToSalonTimeString(_validFromTime!);
        validToTimeStr = _timeOfDayToSalonTimeString(_validToTime!);
      }

      final double discountValue = _discountType != 'free_service'
          ? double.parse(_discountValueController.text)
          : 0;

      final int? minAdvanceDays = _offerTriggerType == 'advance_booking'
          ? (int.tryParse(_minAdvanceDaysController.text) ?? 30)
          : null;

      final Map<String, dynamic> offerData = {
        'salon_id': widget.salonId,
        'title': _titleController.text.trim(),
        'description': _descriptionController.text.trim(),
        'discount_type': _discountType,
        'discount_value': discountValue,
        'points_required': int.tryParse(_pointsRequiredController.text) ?? 0,
        // plain salon-local dates, built from y/m/d (no timezone conversion)
        'valid_from': _dateKey(_validFrom),
        'valid_to': _dateKey(_validTo),
        'valid_from_time': validFromTimeStr,
        'valid_to_time': validToTimeStr,
        'offer_trigger_type': _offerTriggerType,
        'min_advance_days': minAdvanceDays,
        'usage_limit': _usageLimitController.text.isNotEmpty
            ? int.parse(_usageLimitController.text)
            : null,
        // an absolute moment: always UTC
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      };

      // Scope rows. Services / variants that are no longer active (or have
      // no price any more) are dropped and the owner is told.
      final coversAll = _selectionCoversAll;
      final activeServiceIds = _selection.servicePricedVariantIds.keys.toSet();
      int droppedCount = 0;
      final List<Map<String, dynamic>> serviceRows = [];
      if (!coversAll) {
        for (final sid in _selection.allVariantServices) {
          if (!activeServiceIds.contains(sid)) {
            droppedCount++;
            continue;
          }
          serviceRows.add({'service_id': sid, 'variant_id': null});
        }
        for (final vid in _selection.variantIds) {
          final meta = _variantMeta[vid];
          if (meta == null) {
            droppedCount++;
            continue;
          }
          serviceRows.add({
            'service_id': meta['service_id'] as int,
            'variant_id': vid,
          });
        }
        if (serviceRows.isEmpty) {
          throw Exception('Please select at least one service or variant');
        }
      }
      // coversAll => NO rows = the offer applies to every service

      int offerId;

      if (_isEditing) {
        offerId = widget.editingOffer!['id'] as int;
        await supabase.from('offers').update(offerData).eq('id', offerId);

        final oldScope = _editScopeRows
            .map<Map<String, dynamic>>(
              (os) => {
                'offer_id': offerId,
                'service_id': os['service_id'],
                'variant_id': os['variant_id'],
              },
            )
            .toList();

        await supabase.from('offer_services').delete().eq('offer_id', offerId);

        try {
          if (serviceRows.isNotEmpty) {
            await supabase
                .from('offer_services')
                .insert(
                  serviceRows.map((r) => {...r, 'offer_id': offerId}).toList(),
                );
          }
        } catch (e) {
          if (oldScope.isNotEmpty) {
            try {
              await supabase.from('offer_services').insert(oldScope);
            } catch (restoreError) {
              debugPrint('❌ Could not restore old offer scope: $restoreError');
            }
          }
          rethrow;
        }
      } else {
        final insertData = {
          ...offerData,
          'is_active': true,
          'used_count': 0,
          'created_at': DateTime.now().toUtc().toIso8601String(),
        };

        final inserted = await supabase
            .from('offers')
            .insert(insertData)
            .select('id')
            .single();
        offerId = inserted['id'] as int;
        createdOfferId = offerId;

        try {
          if (serviceRows.isNotEmpty) {
            await supabase
                .from('offer_services')
                .insert(
                  serviceRows.map((r) => {...r, 'offer_id': offerId}).toList(),
                );
          }
        } catch (e) {
          try {
            await supabase.from('offers').delete().eq('id', offerId);
            createdOfferId = null;
          } catch (cleanupError) {
            debugPrint('❌ Could not remove half-created offer: $cleanupError');
          }
          rethrow;
        }
      }

      bool notifyFailed = false;
      String notifyNote = ''; // what really happened with the notification
      if (shouldNotify) {
        try {
          final res = await supabase
              .rpc('notify_offer_followers', params: {'p_offer_id': offerId})
              .timeout(const Duration(seconds: 20));

          if (res is Map && res['success'] == false) {
            notifyFailed = true;
            debugPrint('⚠️ notify_offer_followers: ${res['message']}');
          } else if (res is Map) {
            final notified = (res['notified'] as num?)?.toInt() ?? 0;
            final pushFailed = (res['push_failed'] as num?)?.toInt() ?? 0;
            final reason = res['reason']?.toString();
            debugPrint('📤 notify_offer_followers: $res');

            if (notified == 0) {
              notifyNote = reason == 'no_followers'
                  ? ' No followers to notify yet.'
                  : (reason == 'already_notified'
                        ? ' Followers were already notified.'
                        : '');
            } else if (pushFailed > 0) {
              notifyFailed = true;
              notifyNote =
                  ' $notified follower${notified == 1 ? '' : 's'} notified in the app, '
                  'but $pushFailed push notification${pushFailed == 1 ? '' : 's'} could not be sent.';
            } else {
              notifyNote =
                  ' $notified follower${notified == 1 ? '' : 's'} notified.';
            }
          }
        } on TimeoutException {
          debugPrint('⏱ notify_offer_followers is still running on the server');
        } catch (e) {
          notifyFailed = true;
          debugPrint('⚠️ notify_offer_followers failed: $e');
        }
      }

      _saved = true;

      if (!mounted) return;

      final droppedNote = droppedCount > 0
          ? ' ($droppedCount unavailable service/variant${droppedCount == 1 ? ' was' : 's were'} removed from the offer)'
          : '';

      _showSnackBar(
        (_isEditing
                ? '✏️ Offer updated successfully'
                : (notifyFailed
                      ? '✨ Offer created, but the notification had a problem.'
                      : '✨ Offer created successfully!')) +
            (_isEditing ? '' : notifyNote) +
            droppedNote,
        (notifyFailed || droppedCount > 0)
            ? Colors.orange
            : context.successColor,
      );

      Navigator.pop(context, true);
    } catch (e) {
      debugPrint('Error saving offer: $e (created id: $createdOfferId)');
      if (!mounted) return;
      _showSnackBar(
        'Failed to save offer. ${_shortError(e)}',
        context.errorColor,
      );
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  // ============================================
  // SHARED UI HELPERS
  // ============================================
  Widget _buildStepHeader(String title, String subtitle) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'STEP ${_currentStep + 1} OF $_totalSteps',
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: AppTheme.primary,
              letterSpacing: 1.2,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            title,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
              color: _textColor,
            ),
          ),
          const SizedBox(height: 4),
          Text(subtitle, style: TextStyle(fontSize: 13, color: _subTextColor)),
        ],
      ),
    );
  }

  Widget _buildInfoBanner(String message, IconData icon, Color color) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: _isDark ? 0.15 : 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: 13,
                color: _isDark ? Colors.white70 : Colors.grey[800],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCard({
    required IconData icon,
    required Color color,
    required String title,
    required List<Widget> children,
  }) {
    return SizedBox(
      width: double.infinity,
      child: Card(
        color: _cardBg,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(icon, color: color),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      title,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: _textColor,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              ...children,
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTextField({
    required TextEditingController controller,
    required String label,
    required String hint,
    required IconData icon,
    TextInputType keyboardType = TextInputType.text,
    int maxLines = 1,
    String? helperText,
    String? Function(String?)? validator,
    List<TextInputFormatter>? inputFormatters,
    ValueChanged<String>? onChanged,
  }) {
    final isDark = _isDark;
    return TextFormField(
      controller: controller,
      style: TextStyle(color: _textColor),
      keyboardType: keyboardType,
      maxLines: maxLines,
      inputFormatters: inputFormatters,
      validator: validator,
      onChanged: onChanged,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        helperText: helperText,
        helperStyle: TextStyle(
          fontSize: 11,
          color: isDark ? Colors.white70 : Colors.grey[500],
        ),
        hintStyle: TextStyle(color: isDark ? Colors.white70 : Colors.grey),
        prefixIcon: Icon(icon, color: isDark ? Colors.white70 : Colors.grey),
        errorStyle: TextStyle(color: isDark ? Colors.red[300] : Colors.red),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: _borderColor),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: _borderColor),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: AppTheme.primary, width: 2),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: Colors.red, width: 1),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: Colors.red, width: 2),
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 12,
        ),
        fillColor: _fieldFill,
        filled: true,
      ),
    );
  }

  // ============================================
  // STEP INDICATOR
  // ============================================
  static const List<Map<String, dynamic>> _stepMeta = [
    {'label': 'Details', 'icon': Icons.local_offer},
    {'label': 'Validity', 'icon': Icons.event},
    {'label': 'Scope', 'icon': Icons.tune},
    {'label': 'Review', 'icon': Icons.check_circle},
  ];

  Widget _buildStepIndicatorRow() {
    final isMobile = !_isWeb;
    final circleSize = isMobile ? 34.0 : 42.0;

    return Container(
      width: double.infinity,
      color: _cardBg,
      padding: EdgeInsets.symmetric(
        horizontal: isMobile ? 12 : 20,
        vertical: isMobile ? 12 : 16,
      ),
      child: Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (int i = 0; i < _stepMeta.length; i++) ...[
                _buildStepCircle(
                  i,
                  _stepMeta[i]['label'] as String,
                  _stepMeta[i]['icon'] as IconData,
                  isMobile,
                ),
                if (i != _stepMeta.length - 1)
                  Container(
                    width: isMobile ? 24 : 44,
                    height: 2,
                    margin: EdgeInsets.only(top: circleSize / 2 - 1),
                    color: _furthestStep > i
                        ? AppTheme.primary
                        : (_isDark ? Colors.grey[700] : Colors.grey[300]),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStepCircle(
    int step,
    String label,
    IconData icon,
    bool isMobile,
  ) {
    final isActive = _currentStep == step;
    final isCompleted = _furthestStep > step;
    final isDark = _isDark;
    final size = isMobile ? 34.0 : 42.0;
    final iconSize = isMobile ? 16.0 : 20.0;
    final canTap = step <= _furthestStep;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: canTap ? () => _goToStep(step) : null,
      child: SizedBox(
        width: isMobile ? 56 : 68,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: size,
              height: size,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: isCompleted
                    ? AppTheme.primary
                    : (isActive
                          ? AppTheme.primary.withValues(alpha: 0.1)
                          : (isDark ? Colors.grey[800] : Colors.grey[200])),
                border: Border.all(
                  color: isActive
                      ? AppTheme.primary
                      : (isDark ? Colors.grey[600]! : Colors.grey[300]!),
                  width: isActive ? 2 : 1.5,
                ),
              ),
              child: Center(
                child: isCompleted
                    ? Icon(Icons.check, size: iconSize, color: Colors.white)
                    : Icon(
                        icon,
                        size: iconSize,
                        color: isActive ? AppTheme.primary : Colors.grey[500],
                      ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              label,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: isMobile ? 10 : 11,
                color: isActive
                    ? AppTheme.primary
                    : (isDark ? Colors.white60 : Colors.grey[500]),
                fontWeight: isActive ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ============================================
  // STEP 0 — Details (with Offer Type)
  // ============================================
  Widget _buildStep0() {
    return Form(
      key: _detailsFormKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildStepHeader(
            'Offer Details',
            'Give your offer a name, choose the type, and set the discount.',
          ),

          // the salon's plan does not include offers (the database would
          // refuse the save)
          if (_offersAllowed == false) ...[
            _buildInfoBanner(_kPlanMessage, Icons.lock_outline, Colors.red),
            const SizedBox(height: 16),
          ],

          // Offer Type Selection
          _buildCard(
            icon: Icons.category,
            color: Colors.purple,
            title: 'Offer Type',
            children: [
              ..._offerTypeLabels.entries.map((entry) {
                final type = entry.key;
                final isSelected = _offerTriggerType == type;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: InkWell(
                    onTap: () {
                      setState(() {
                        _offerTriggerType = type;
                        if (type == 'appointment_time') {
                          _hasTimeRestriction = true;
                          _validFromTime ??= _kDefaultWindowStart;
                          _validToTime ??= _kDefaultWindowEnd;
                        } else {
                          _hasTimeRestriction = false;
                          _validFromTime = null;
                          _validToTime = null;
                        }
                      });
                    },
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: isSelected
                            ? AppTheme.primary.withValues(alpha: 0.1)
                            : _fieldFill,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: isSelected ? AppTheme.primary : _borderColor,
                          width: isSelected ? 2 : 1,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            _offerTypeIcons[type],
                            color: isSelected
                                ? AppTheme.primary
                                : _subTextColor,
                            size: 22,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  entry.value,
                                  style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    color: isSelected
                                        ? AppTheme.primary
                                        : _textColor,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  _offerTypeDescriptions[type] ?? '',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: _subTextColor,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (isSelected)
                            Icon(
                              Icons.check_circle,
                              color: AppTheme.primary,
                              size: 22,
                            ),
                        ],
                      ),
                    ),
                  ),
                );
              }),
            ],
          ),
          const SizedBox(height: 16),

          _buildCard(
            icon: Icons.local_offer,
            color: AppTheme.primary,
            title: 'Basic Information',
            children: [
              _buildTextField(
                controller: _titleController,
                label: 'Offer Title *',
                hint: 'e.g., Summer Sale',
                icon: Icons.title,
                inputFormatters: [LengthLimitingTextInputFormatter(_kTitleMax)],
                validator: (v) {
                  if (v == null || v.trim().isEmpty) {
                    return 'Please enter offer title';
                  }
                  if (v.trim().length < 3) {
                    return 'Title must be at least 3 characters';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),
              _buildTextField(
                controller: _descriptionController,
                label: 'Description (Optional)',
                hint: 'Describe your offer...',
                icon: Icons.description,
                maxLines: 3,
                inputFormatters: [
                  LengthLimitingTextInputFormatter(_kDescriptionMax),
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),
          _buildCard(
            icon: Icons.sell,
            color: Colors.green,
            title: 'Discount',
            children: [
              _buildDiscountTypeChips(),
              if (_discountType != 'free_service') ...[
                const SizedBox(height: 16),
                _buildTextField(
                  controller: _discountValueController,
                  label: _discountType == 'percentage'
                      ? 'Discount Value (%) *'
                      : 'Discount Amount ($_salonCurrencySymbol) *',
                  hint: _discountType == 'percentage'
                      ? 'e.g., 20'
                      : 'e.g., 500',
                  icon: _discountType == 'percentage'
                      ? Icons.percent
                      : Icons.payments,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                  ],
                  onChanged: (_) => setState(() {}),
                  validator: (v) {
                    if (v == null || v.isEmpty) {
                      return 'Please enter discount value';
                    }
                    final n = double.tryParse(v);
                    if (n == null) return 'Please enter a valid number';
                    if (n <= 0) return 'Must be greater than 0';
                    if (_discountType == 'percentage' && n > 100) {
                      return 'Percentage cannot exceed 100%';
                    }
                    if (_discountType == 'fixed' &&
                        !_currencyUsesDecimals &&
                        v.contains('.')) {
                      final decPart = v.split('.').last;
                      if (decPart.isNotEmpty && int.tryParse(decPart) != 0) {
                        return '${widget.currencyCode} does not use decimals';
                      }
                    }
                    return null;
                  },
                ),
              ] else
                _buildInfoBanner(
                  'Customers will get the selected service(s) for free.',
                  Icons.card_giftcard,
                  Colors.green,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDiscountTypeChips() {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        _buildChoiceChip('Percentage %', 'percentage', Icons.percent),
        _buildChoiceChip(
          'Fixed $_salonCurrencySymbol',
          'fixed',
          Icons.payments,
        ),
        _buildChoiceChip('Free Service', 'free_service', Icons.card_giftcard),
      ],
    );
  }

  Widget _buildChoiceChip(String label, String value, IconData icon) {
    final isSelected = _discountType == value;
    return ChoiceChip(
      avatar: Icon(
        icon,
        size: 16,
        color: isSelected
            ? AppTheme.primary
            : (_isDark ? Colors.white70 : Colors.black54),
      ),
      label: Text(
        label,
        style: TextStyle(
          color: isSelected
              ? AppTheme.primary
              : (_isDark ? Colors.white70 : Colors.black87),
          fontWeight: isSelected ? FontWeight.w600 : FontWeight.normal,
        ),
      ),
      showCheckmark: false,
      selected: isSelected,
      onSelected: (sel) {
        if (sel) setState(() => _discountType = value);
      },
      selectedColor: AppTheme.primary.withValues(alpha: 0.15),
      backgroundColor: _cardBg,
      side: BorderSide(
        color: isSelected
            ? AppTheme.primary
            : (_isDark ? Colors.white12 : Colors.grey.shade300),
      ),
    );
  }

  // ============================================
  // STEP 1 — Validity
  // ============================================
  Widget _buildStep1() {
    // date arithmetic: a day is 23 / 25 hours on a DST change
    final days = _daysInclusive(_validFrom, _validTo);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildStepHeader('Validity Period', _validityStepSubtitle),
        _buildCard(
          icon: Icons.event,
          color: Colors.blue,
          title: _validityCardTitle,
          children: [
            _buildDateRangeField(),
            if (days > 0)
              _buildInfoBanner(
                '$_validityExplanation\n'
                '(${_datesAreAppointmentDates ? 'Appointment dates' : 'Booking period'}: '
                '$days day${days == 1 ? '' : 's'})',
                Icons.info_outline,
                Colors.blue,
              ),
          ],
        ),
        const SizedBox(height: 16),

        if (_offerTriggerType == 'appointment_time') ...[
          _buildTimeRestrictionCard(),
        ] else if (_offerTriggerType == 'booking_time') ...[
          _buildBookingTimeInfoCard(),
        ] else if (_offerTriggerType == 'advance_booking') ...[
          _buildAdvanceBookingCard(),
        ],
      ],
    );
  }

  Widget _buildTimeRestrictionCard() {
    return _buildCard(
      icon: Icons.access_time,
      color: Colors.purple,
      title: 'Time Window',
      children: [
        Text(
          'Offer valid only if the appointment STARTS within these hours (e.g., happy hour)',
          style: TextStyle(fontSize: 12, color: _subTextColor),
        ),
        const SizedBox(height: 16),
        _buildTimeRangePicker(),
        if (_isOvernightWindow) ...[
          const SizedBox(height: 8),
          _buildInfoBanner(
            'Overnight window: from ${_formatTime(_validFromTime!)} until '
            '${_formatTime(_validToTime!)} the next morning. '
            'The hours after midnight are checked against the appointment\'s '
            'own date.',
            Icons.nightlight_round,
            Colors.indigo,
          ),
        ],
        if (_isDifferentTimezone) ...[
          const SizedBox(height: 8),
          _buildInfoBanner(
            'Times are interpreted in the salon\'s local timezone (${TimezoneService.getTimezoneNameFor(_effectiveSalonTimezone)}).',
            Icons.public,
            Colors.blue,
          ),
        ],
      ],
    );
  }

  Widget _buildBookingTimeInfoCard() {
    return _buildCard(
      icon: Icons.flash_on,
      color: Colors.orange,
      title: 'Booking Time',
      children: [
        _buildInfoBanner(
          'This offer is valid for bookings made now (during the validity period), regardless of the appointment date.',
          Icons.info_outline,
          Colors.orange,
        ),
        const SizedBox(height: 8),
        _buildInfoBanner(
          'Perfect for limited-time promotions like "Book today and get 20% off".',
          Icons.lightbulb_outline,
          Colors.blue,
        ),
      ],
    );
  }

  Widget _buildAdvanceBookingCard() {
    return _buildCard(
      icon: Icons.calendar_month,
      color: Colors.teal,
      title: 'Advance Booking',
      children: [
        _buildInfoBanner(
          'Offer valid only if the appointment is booked at least X days in advance.',
          Icons.info_outline,
          Colors.teal,
        ),
        const SizedBox(height: 16),
        Text(
          'Minimum advance days *',
          style: TextStyle(
            fontWeight: FontWeight.w600,
            color: _textColor,
            fontSize: 14,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: _advanceDaysOptions.map((days) {
            final isSelected = _minAdvanceDays == days;
            return ChoiceChip(
              label: Text('$days days'),
              selected: isSelected,
              onSelected: (sel) {
                if (sel) {
                  setState(() {
                    _minAdvanceDays = days;
                    _minAdvanceDaysController.text = days.toString();
                  });
                }
              },
              selectedColor: AppTheme.primary.withValues(alpha: 0.15),
              backgroundColor: _cardBg,
              side: BorderSide(
                color: isSelected
                    ? AppTheme.primary
                    : (_isDark ? Colors.white12 : Colors.grey.shade300),
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 12),
        _buildTextField(
          controller: _minAdvanceDaysController,
          label: 'Custom advance days',
          hint: 'e.g., 45',
          icon: Icons.timer,
          helperText:
              'Appointment must be at least this many days ahead (max $_kMaxAdvanceDays)',
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          onChanged: (v) {
            final n = int.tryParse(v);
            if (n != null && n > 0 && n <= _kMaxAdvanceDays) {
              setState(() => _minAdvanceDays = n);
            }
          },
          validator: (v) {
            if (v == null || v.isEmpty) {
              return 'Please enter minimum advance days';
            }
            final n = int.tryParse(v);
            if (n == null) return 'Invalid number';
            if (n <= 0) return 'Must be greater than 0';
            if (n > _kMaxAdvanceDays) return 'Max $_kMaxAdvanceDays days';
            return null;
          },
        ),
        if (_minAdvanceDays > 0) ...[
          const SizedBox(height: 12),
          _buildInfoBanner(
            'Customers who book at least $_minAdvanceDays day${_minAdvanceDays == 1 ? '' : 's'} in advance will get this offer.',
            Icons.check_circle_outline,
            Colors.green,
          ),
          // The database opens the salon's booking calendar for this offer
          // (booking_window_days: offer days + 14) - for every booking.
          _buildInfoBanner(
            'While this offer is running, the salon calendar opens up to '
            '$_calendarOpensDays days ahead for ALL customers (not only for '
            'this offer). It goes back to normal after the last booking date.',
            Icons.event_available,
            Colors.orange,
          ),
        ],
      ],
    );
  }

  Widget _buildDateRangeField() {
    final df = DateFormat('MMM dd, yyyy');
    return InkWell(
      onTap: _selectDateRange,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: _fieldFill,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: _borderColor),
        ),
        child: Row(
          children: [
            const Icon(Icons.calendar_today, color: AppTheme.primary, size: 20),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                '${df.format(_validFrom)}  →  ${df.format(_validTo)}',
                style: TextStyle(fontSize: 14, color: _textColor),
              ),
            ),
            Icon(
              Icons.arrow_drop_down,
              color: _isDark ? Colors.white70 : Colors.grey,
            ),
          ],
        ),
      ),
    );
  }

  // Same time picker fields as the Create Salon screen
  // (alertBox/time_picker_dialog.dart)
  Widget _buildTimeRangePicker() {
    return Row(
      children: [
        Expanded(
          child: TimePickerField(
            label: 'Start Time',
            initialTime: _validFromTime ?? _kDefaultWindowStart,
            isRequired: true,
            onTimeSelected: (time) {
              setState(() => _validFromTime = time);
            },
          ),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: TimePickerField(
            label: 'End Time',
            initialTime: _validToTime ?? _kDefaultWindowEnd,
            isRequired: true,
            onTimeSelected: (time) {
              setState(() => _validToTime = time);
            },
          ),
        ),
      ],
    );
  }

  // ============================================
  // STEP 2 — Scope + Limits + Notify
  // ============================================
  Widget _buildStep2() {
    return Form(
      key: _limitsFormKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildStepHeader(
            'Scope & Limits',
            'Pick the services or variants and set optional limits.',
          ),
          _buildCard(
            icon: Icons.content_cut,
            color: Colors.indigo,
            title: 'Service Menu',
            children: [_buildServiceMenuTree()],
          ),
          const SizedBox(height: 16),
          _buildCard(
            icon: Icons.tune,
            color: Colors.orange,
            title: 'Limits',
            children: [
              _buildTextField(
                controller: _pointsRequiredController,
                label: 'Points Required',
                hint: '0 (available for all customers)',
                icon: Icons.stars,
                helperText: 'Loyalty points needed to claim (salon-specific)',
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                validator: (v) {
                  if (v == null || v.isEmpty) return null;
                  final n = int.tryParse(v);
                  if (n == null) return 'Invalid number';
                  if (n < 0) return 'Cannot be negative';
                  return null;
                },
              ),
              const SizedBox(height: 12),
              _buildTextField(
                controller: _usageLimitController,
                label: 'Usage Limit (Optional)',
                hint: 'e.g., 10 (first 10 only)',
                icon: Icons.confirmation_number,
                helperText: 'Leave empty for unlimited uses',
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                validator: (v) {
                  if (v == null || v.isEmpty) return null;
                  final n = int.tryParse(v);
                  if (n == null) return 'Invalid number';
                  if (n <= 0) return 'Must be greater than 0';
                  return null;
                },
              ),
            ],
          ),
          if (!_isEditing) ...[
            const SizedBox(height: 16),
            _buildCard(
              icon: Icons.notifications_active,
              color: Colors.blue,
              title: 'Notifications',
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Notify Followers',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: _textColor,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Send a push notification to all salon followers',
                            style: TextStyle(
                              fontSize: 12,
                              color: _subTextColor,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Switch(
                      value: _sendNotification,
                      onChanged: (v) => setState(() => _sendNotification = v),
                      activeThumbColor: AppTheme.primary,
                    ),
                  ],
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  // ============================================
  // SERVICE MENU TREE
  // ============================================
  Widget _buildServiceMenuTree() {
    if (_isLoadingServices) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(
          child: CircularProgressIndicator(color: AppTheme.primary),
        ),
      );
    }

    if (_availableServices.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          'No services available. Add services first.',
          textAlign: TextAlign.center,
          style: TextStyle(color: _subTextColor),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _fieldFill,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: _isDark ? Colors.grey[800]! : Colors.grey[200]!,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildSelectionSummary(),
          const Divider(height: 12),
          ..._serviceMenuTree.map((cat) => _buildOfferMenuCategoryBlock(cat)),
        ],
      ),
    );
  }

  Widget _buildSelectionSummary() {
    final serviceCount = _selection.allVariantServices.length;
    final variantCount = _selection.variantIds.length;
    final parts = <String>[];
    if (_selectionCoversAll) {
      parts.add('All services (new services included)');
    } else {
      if (serviceCount > 0) parts.add('$serviceCount service(s)');
      if (variantCount > 0) parts.add('$variantCount variant(s)');
    }

    final hasSelectable = _serviceMenuTree.any((cat) {
      for (final s in (cat['services'] as List)) {
        final variants = s['variants'] as List;
        if (variants.any((v) {
          final p = v['price'];
          return p != null && (p as num) > 0;
        })) {
          return true;
        }
      }
      return false;
    });

    return Row(
      children: [
        Expanded(
          child: Text(
            parts.isEmpty ? 'Nothing selected' : parts.join(' · '),
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: parts.isEmpty ? _subTextColor : AppTheme.primary,
            ),
          ),
        ),
        TextButton(
          onPressed: hasSelectable
              ? () {
                  setState(() {
                    if (_selection.isEmpty) {
                      for (final cat in _serviceMenuTree) {
                        for (final s in (cat['services'] as List)) {
                          final sid = s['id'] as int;
                          final priced =
                              _selection.servicePricedVariantIds[sid] ?? [];
                          if (priced.isNotEmpty) {
                            _selection.allVariantServices.add(sid);
                          }
                        }
                      }
                      _selection.variantIds.clear();
                    } else {
                      _selection.clear();
                    }
                  });
                }
              : null,
          child: Text(_selection.isEmpty ? 'Select All' : 'Clear All'),
        ),
      ],
    );
  }

  List<String> get _serifFallback => const [
    'Georgia',
    'Times New Roman',
    'serif',
  ];

  Widget _buildOfferMenuCategoryBlock(Map<String, dynamic> cat) {
    final color = _hexToMenuColor(cat['color']?.toString() ?? '#FF6B8B');
    final services = cat['services'] as List;
    final description = (cat['description'] ?? '').toString();

    return Container(
      margin: const EdgeInsets.only(bottom: 14, top: 6),
      padding: const EdgeInsets.fromLTRB(14, 16, 14, 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: _isDark ? 0.10 : 0.08),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: color.withValues(alpha: 0.22)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Text(
              cat['display_name']?.toString() ?? 'Category',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: 'serif',
                fontFamilyFallback: _serifFallback,
                fontStyle: FontStyle.italic,
                fontSize: 21,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ),
          if (description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Center(
                child: Text(
                  description,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 11,
                    fontStyle: FontStyle.italic,
                    color: _subTextColor,
                  ),
                ),
              ),
            ),
          const SizedBox(height: 8),
          Center(
            child: Container(
              width: 120,
              height: 2,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(2),
                gradient: LinearGradient(
                  colors: [
                    color.withValues(alpha: 0.1),
                    color.withValues(alpha: 0.9),
                    color.withValues(alpha: 0.1),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          ...List.generate(services.length, (i) {
            return _buildOfferServiceBlock(
              services[i] as Map<String, dynamic>,
              color,
              i,
            );
          }),
        ],
      ),
    );
  }

  Widget _buildOfferServiceBlock(
    Map<String, dynamic> service,
    Color catColor,
    int index,
  ) {
    final sid = service['id'] as int;
    final variants = service['variants'] as List;

    final pricedVariantIds =
        _selection.servicePricedVariantIds[sid] ?? const <int>[];

    final hasVariants = variants.isNotEmpty;
    final hasPricedVariants = pricedVariantIds.isNotEmpty;

    final isFull = _selection.isServiceFullySelected(sid);
    final isPartial = _selection.isServicePartial(sid);

    final canSelectService = hasVariants && hasPricedVariants;

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: canSelectService
                ? () {
                    setState(() {
                      _selection.toggleServiceAll(sid, pricedVariantIds);
                    });
                  }
                : null,
            borderRadius: BorderRadius.circular(8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '${index + 1}. ${(service['name']?.toString() ?? 'Service').toUpperCase()}',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.3,
                      color: canSelectService ? _textColor : _subTextColor,
                    ),
                  ),
                ),
                if (!hasVariants)
                  _buildStatusBadge(
                    'No variants',
                    Colors.orange,
                    Icons.warning_amber,
                  )
                else if (!hasPricedVariants)
                  _buildStatusBadge(
                    'No price set',
                    Colors.orange,
                    Icons.warning_amber,
                  )
                else
                  _buildStatusBadge(
                    '${pricedVariantIds.length} priced',
                    Colors.green,
                    Icons.check_circle_outline,
                  ),
                const SizedBox(width: 6),
                SizedBox(
                  width: 24,
                  height: 24,
                  child: Checkbox(
                    tristate: true,
                    value: isFull ? true : (isPartial ? null : false),
                    onChanged: canSelectService
                        ? (_) {
                            setState(() {
                              _selection.toggleServiceAll(
                                sid,
                                pricedVariantIds,
                              );
                            });
                          }
                        : null,
                    activeColor: AppTheme.primary,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
              ],
            ),
          ),
          if (hasVariants)
            Padding(
              padding: const EdgeInsets.only(left: 22, top: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: variants.map((v) {
                  return _buildOfferVariantRow(
                    service,
                    v as Map<String, dynamic>,
                    catColor,
                  );
                }).toList(),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildStatusBadge(String text, Color color, IconData icon) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 10, color: color),
          const SizedBox(width: 3),
          Text(
            text,
            style: TextStyle(
              fontSize: 9,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOfferVariantRow(
    Map<String, dynamic> service,
    Map<String, dynamic> variant,
    Color catColor,
  ) {
    final sid = service['id'] as int;
    final vid = variant['id'] as int;
    final price = variant['price'] as double?;
    final duration = variant['duration'] as int?;
    final label = variant['label']?.toString() ?? 'Standard';

    final hasPrice = price != null && price > 0;

    final serviceFull = _selection.isServiceFullySelected(sid);
    final variantChecked = serviceFull || _selection.isVariantSelected(vid);

    final pricedVariantIds =
        _selection.servicePricedVariantIds[sid] ?? const <int>[];

    return InkWell(
      onTap: hasPrice
          ? () {
              setState(() {
                _selection.toggleVariant(sid, vid, pricedVariantIds);
              });
            }
          : null,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            SizedBox(
              width: 20,
              height: 20,
              child: Checkbox(
                value: variantChecked,
                onChanged: hasPrice
                    ? (_) {
                        setState(() {
                          _selection.toggleVariant(sid, vid, pricedVariantIds);
                        });
                      }
                    : null,
                activeColor: AppTheme.primary,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: hasPrice ? _textColor : _subTextColor,
                    ),
                  ),
                  if (duration != null && duration > 0)
                    Text(
                      '$duration min',
                      style: TextStyle(fontSize: 11, color: _subTextColor),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (!hasPrice)
              _buildStatusBadge('No price', Colors.orange, Icons.warning_amber)
            else
              Text(
                _currencyService.format(
                  price: price,
                  currencyCode: widget.currencyCode,
                  withComma: false,
                ),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.primary,
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ============================================
  // STEP 3 — Review
  // ============================================
  String get _discountSummary {
    if (_discountType == 'free_service') return 'Free Service';
    final v = double.tryParse(_discountValueController.text);
    if (v == null) return 'Not set';
    if (_discountType == 'percentage') {
      return '${_discountValueController.text}% OFF';
    }
    return '${_currencyService.format(price: v, currencyCode: widget.currencyCode)} OFF';
  }

  String get _servicesSummary {
    final serviceCount = _selection.allVariantServices.length;
    final variantCount = _selection.variantIds.length;

    if (serviceCount == 0 && variantCount == 0) {
      return 'No selection';
    }
    if (_selectionCoversAll) return 'All services (new services included)';

    final List<String> labels = [];

    for (final cat in _serviceMenuTree) {
      for (final s in (cat['services'] as List)) {
        final sid = s['id'] as int;
        if (_selection.allVariantServices.contains(sid)) {
          labels.add('${s['name']} (all variants)');
        } else {
          for (final v in (s['variants'] as List)) {
            final vid = v['id'] as int;
            if (_selection.variantIds.contains(vid)) {
              final vLabel = v['label']?.toString() ?? 'Variant';
              labels.add('${s['name']} · $vLabel');
            }
          }
        }
      }
    }

    if (labels.isEmpty) {
      return '$serviceCount service(s) · $variantCount variant(s)';
    }

    if (labels.length <= 3) {
      return labels.join(', ');
    }
    return '${labels.take(3).join(', ')} +${labels.length - 3} more';
  }

  String get _offerTypeSummary {
    final label = _offerTypeLabels[_offerTriggerType] ?? 'Unknown';
    if (_offerTriggerType == 'appointment_time') {
      final from = _validFromTime != null ? _formatTime(_validFromTime!) : '';
      final to = _validToTime != null ? _formatTime(_validToTime!) : '';
      return '$label\nStarts between $from - $to daily${_isOvernightWindow ? ' (overnight)' : ''}';
    } else if (_offerTriggerType == 'advance_booking') {
      return '$label\nAt least $_minAdvanceDays days ahead (calendar opens up to $_calendarOpensDays days)';
    }
    return label;
  }

  Widget _buildReviewTile({
    required IconData icon,
    required String title,
    required String value,
    required VoidCallback onEdit,
  }) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: _isDark ? Colors.grey[700]! : Colors.grey[200]!,
        ),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppTheme.primary.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, size: 20, color: AppTheme.primary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(fontSize: 12, color: _subTextColor),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: _textColor,
                  ),
                ),
              ],
            ),
          ),
          TextButton(onPressed: onEdit, child: const Text('Edit')),
        ],
      ),
    );
  }

  Widget _buildReviewStep() {
    final df = DateFormat('MMM dd, yyyy');

    final points = int.tryParse(_pointsRequiredController.text) ?? 0;
    final limit = _usageLimitController.text.isEmpty
        ? 'Unlimited uses'
        : '${_usageLimitController.text} uses';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildStepHeader(
          _isEditing ? 'Review & Update' : 'Review & Create',
          'Check everything below, then tap "${_isEditing ? 'Update Offer' : 'Create Offer'}" to finish.',
        ),
        _buildReviewTile(
          icon: _offerTypeIcons[_offerTriggerType] ?? Icons.category,
          title: 'Offer Type',
          value: _offerTypeSummary,
          onEdit: () => _goToStep(0),
        ),
        _buildReviewTile(
          icon: Icons.local_offer,
          title: 'Offer Title',
          value: _titleController.text.trim().isEmpty
              ? 'Not set'
              : _titleController.text.trim(),
          onEdit: () => _goToStep(0),
        ),
        _buildReviewTile(
          icon: Icons.sell,
          title: 'Discount',
          value: _discountSummary,
          onEdit: () => _goToStep(0),
        ),
        _buildReviewTile(
          icon: Icons.event,
          title: _datesAreAppointmentDates
              ? 'Appointment Dates'
              : 'Booking Period',
          value: '${df.format(_validFrom)} → ${df.format(_validTo)}',
          onEdit: () => _goToStep(1),
        ),
        _buildReviewTile(
          icon: Icons.content_cut,
          title: 'Service / Variant Scope',
          value: _servicesSummary,
          onEdit: () => _goToStep(2),
        ),
        _buildReviewTile(
          icon: Icons.tune,
          title: 'Points Required · Usage Limit',
          value: '$points pts · $limit',
          onEdit: () => _goToStep(2),
        ),
        if (!_isEditing)
          _buildReviewTile(
            icon: Icons.notifications_active,
            title: 'Notify Followers',
            value: _sendNotification ? 'Yes' : 'No',
            onEdit: () => _goToStep(2),
          ),
        _buildInfoBanner(
          _isEditing
              ? 'Tapping "Update Offer" will save your changes.'
              : 'Tapping "Create Offer" will publish this offer with the details above.',
          Icons.info_outline,
          AppTheme.primary,
        ),
      ],
    );
  }

  /// The salon's timezone could not be loaded: nothing is shown or saved with
  /// a guessed timezone.
  Widget _buildTimezoneError() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.cloud_off,
              size: 56,
              color: _isDark ? Colors.white30 : Colors.grey[400],
            ),
            const SizedBox(height: 16),
            Text(
              'Could not load the salon settings (timezone).\n\n'
              'The offer dates depend on it. Please check your connection and try again.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: _subTextColor),
            ),
            const SizedBox(height: 20),
            ElevatedButton.icon(
              onPressed: _bootstrap,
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

  Widget _buildStepContent() {
    // Show loading while the timezone is loading (initial)
    if (_isLoadingTimezone && _currentStep == 0) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(color: AppTheme.primary),
              const SizedBox(height: 16),
              Text(
                'Loading salon timezone...',
                style: TextStyle(color: _subTextColor),
              ),
            ],
          ),
        ),
      );
    }

    if (_tzBlocked) {
      return _buildTimezoneError();
    }

    switch (_currentStep) {
      case 0:
        return _buildStep0();
      case 1:
        return _buildStep1();
      case 2:
        return _buildStep2();
      case 3:
        return _buildReviewStep();
      default:
        return const SizedBox();
    }
  }

  // ============================================
  // STEP ACTIONS
  // ============================================
  Widget _buildStepActions() {
    final isDark = _isDark;
    final isLastStep = _currentStep == _totalSteps - 1;
    final busy = _isSaving;
    final locked = busy || _isLoadingTimezone || _tzBlocked;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Row(
          children: [
            if (_currentStep > 0) ...[
              Expanded(
                child: OutlinedButton(
                  onPressed: locked
                      ? null
                      : () => setState(() => _currentStep--),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    side: BorderSide(
                      color: isDark ? Colors.grey[700]! : Colors.grey[300]!,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: const [
                        Icon(Icons.arrow_back, size: 18),
                        SizedBox(width: 6),
                        Text('Back'),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
            ],
            Expanded(
              flex: _currentStep > 0 ? 2 : 1,
              child: ElevatedButton(
                onPressed: locked ? null : (isLastStep ? _saveOffer : _goNext),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primary,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: busy
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: const [
                          SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              color: Colors.white,
                              strokeWidth: 2,
                            ),
                          ),
                          SizedBox(width: 10),
                          Flexible(
                            child: Text(
                              'Saving...',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      )
                    : FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              isLastStep
                                  ? (_isEditing
                                        ? 'Update Offer'
                                        : 'Create Offer')
                                  : 'Continue',
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Icon(
                              isLastStep
                                  ? Icons.check_circle
                                  : Icons.arrow_forward,
                              size: 20,
                            ),
                          ],
                        ),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ============================================
  // BUILD
  // ============================================
  @override
  Widget build(BuildContext context) {
    final isDark = context.isDarkMode;
    final isWeb = context.isWeb;

    // ✅ PopScope: phone back button, browser back button and the app bar
    // arrow all go through _handleBack().
    //   canPop: false → the screen is never closed automatically
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        _handleBack();
      },
      child: Scaffold(
        backgroundColor: isDark ? const Color(0xFF121212) : Colors.white,
        appBar: AppBar(
          title: Text(
            _isEditing ? 'Edit Offer' : 'Create New Offer',
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.bold,
            ),
          ),
          backgroundColor: AppTheme.primary,
          foregroundColor: Colors.white,
          elevation: 0,
          centerTitle: isWeb,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back, color: Colors.white),
            onPressed: _handleBack,
            tooltip: 'Back',
          ),
        ),
        body: SafeArea(
          child: Container(
            color: isDark ? const Color(0xFF121212) : Colors.grey[50],
            // ✅ FIX: the scroll view spans the FULL screen width, so on web the
            // scrollbar sits at the far-right edge of the screen (same as the
            // Create Salon screen). The max-width centering (1000px on web) is
            // applied INSIDE the scroll view, so the content layout looks
            // exactly the same as before. On mobile nothing changes.
            child: SingleChildScrollView(
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: isWeb ? 1000 : double.infinity,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildStepIndicatorRow(),
                      Padding(
                        padding: EdgeInsets.all(isWeb ? 32 : 16),
                        child: _buildStepContent(),
                      ),
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          isWeb ? 32 : 16,
                          0,
                          isWeb ? 32 : 16,
                          isWeb ? 32 : 16,
                        ),
                        child: _buildStepActions(),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
