import 'dart:io' show File;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_application_1/alertBox/show_custom_alert.dart';
import 'package:flutter_application_1/alertBox/time_picker_dialog.dart';
import 'package:flutter_application_1/extensions/context_extensions.dart';
import 'package:flutter_application_1/widgets/service_menu_editor.dart';
import 'package:flutter_application_1/theme/app_theme.dart';
import 'package:flutter_application_1/widgets/spa_compliance.dart';
import 'package:flutter_application_1/widgets/social_links.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:image_cropper/image_cropper.dart';
import '../../services/timezone_service.dart';
import '../../utils/image_compression.dart';
import '../../utils/map_link_utils.dart';
import 'package:geolocator/geolocator.dart';

// ====================================================================
// EDIT BUSINESS SCREEN (class name EditSalonScreen is unchanged)
// View + Edit modes
//
// BACK BUTTON (browser / phone / app bar arrow) — EDIT MODE
//  - Step 2, 3 → goes to the PREVIOUS step (changes are kept)
//  - Step 1 + unsaved changes → asks "Discard changes?" first
//      Discard → back to VIEW mode (changes thrown away)
//  - Step 1 + no changes → back to VIEW mode directly
//  - The Cancel (X) button asks the same question when there are changes.
//  - VIEW mode: back leaves the screen as before.
//
// TIME MODEL
//  - The business timezone is fixed (it is chosen when the business is
//    created). Every calculation of the business uses it.
//  - Business hours are EDITED and SAVED in the BUSINESS timezone (the
//    business's own wall-clock time), converted to UTC with that timezone.
//  - The user's own timezone is only a display reference ("Your time").
//
// VIEW MODE (default):
//  - Shows ONLY the data saved in the DB. Business hours are shown in the
//    business's own timezone.
//  - AppBar: [Edit] [Delete]
//
// EDIT MODE:
//  - Step-by-step wizard (mirrors CreateSalonScreen).
//  Steps:
//   0. Basic (name, business type) + Location + Contact Info (+ logo/cover)
//   1. Business Hours + Currency
//   2. Review & Save
//  - Currency starts from the DB value. It can not be changed once the
//    business has services, offers or bookings (the database enforces it).
//  - Phone: country code picker + number, saved in E.164 (+94771234567).
//    An old local number (0771234567) is read using the business country.
//  - Location: country, province, district, city (+ free text address).
//  - Business types: grouped by business_categories; several can be selected.
//  - AppBar: [Cancel] [Save]
//
// WEB LAYOUT
//  - The scrollbar sits at the far-right edge of the SCREEN (the scroll
//    view spans the full width; the 1000px centering is inside it).
//  - In view mode the back button sits at the far-left edge of the SCREEN.
// ====================================================================
class EditSalonScreen extends StatefulWidget {
  final int salonId;

  const EditSalonScreen({super.key, required this.salonId});

  @override
  State<EditSalonScreen> createState() => _EditSalonScreenState();
}

class _EditSalonScreenState extends State<EditSalonScreen> {
  // ✅ Default business timezone (DB default — NOT user timezone)
  static const String _kDefaultSalonTimezone = 'Asia/Colombo';

  // Default phone / address country (ISO) when nothing else is known
  static const String _kDefaultPhoneIso = 'LK';

  // ==================== MODE ====================
  bool _isEditMode = false;

  // ==================== BACK BUTTON ====================
  bool _isDiscardDialogOpen = false;
  // what the form looked like when edit mode was opened
  String _editSnapshot = '';

  // ==================== STEP MANAGEMENT ====================
  int _currentStep = 0;
  int _furthestStep = 0;
  // static const int _totalSteps = 3;

  // Basic info controllers
  final TextEditingController _nameController = TextEditingController();
  // _addressController = address (free text, exactly as typed)
  final TextEditingController _addressController = TextEditingController();
  final TextEditingController _provinceController = TextEditingController();
  final TextEditingController _districtController = TextEditingController();
  final TextEditingController _cityController = TextEditingController();
  final TextEditingController _phoneController = TextEditingController();
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _descriptionController = TextEditingController();

  // ✅ Web scroll controller (scrollbar at the far-right screen edge)
  final ScrollController _scrollController = ScrollController();

  // Validation flags
  bool _isPhoneValid = true;
  bool _isEmailValid = true;

  // Phone exactly as saved in the DB (VIEW mode)
  String _dbPhone = '';

  // rating + followers (view mode info card)
  double _averageRating = 0.0;
  int _totalReviews = 0;
  int _followersCount = 0;
  bool _isLoadingRating = true;

  // ==================== PHONE COUNTRY CODE ====================
  // ISO country code of the selected dial code (e.g. 'LK' → +94)
  String _phoneIso = _kDefaultPhoneIso;

  // Country list (iso / name / dial / flag) lives in TimezoneService
  List<Map<String, String>> get _supportedDialCodes =>
      TimezoneService.countryDialList;

  Map<String, String> get _currentDialEntry => _supportedDialCodes.firstWhere(
    (c) => c['iso'] == _phoneIso,
    orElse: () => _supportedDialCodes.first,
  );

  String get _currentDial => _currentDialEntry['dial']!;
  String get _currentDialFlag => _currentDialEntry['flag']!;

  // ==================== ADDRESS COUNTRY ====================
  // ISO country code of the salon address (used for filtering salons)
  String _countryIso = _kDefaultPhoneIso;

  Map<String, String> get _countryEntry => _supportedDialCodes.firstWhere(
    (c) => c['iso'] == _countryIso,
    orElse: () => _supportedDialCodes.first,
  );

  String get _countryName => _countryEntry['name']!;
  String get _countryFlag => _countryEntry['flag']!;

  // Images
  File? _logoFile;
  Uint8List? _logoWebBytes;
  File? _coverFile;
  Uint8List? _coverWebBytes;
  String? _currentLogoUrl;
  String? _currentCoverUrl;
  bool _isUploadingLogo = false;
  bool _isUploadingCover = false;

  bool _logoRemoved = false;
  bool _coverRemoved = false;

  // ==================== TIMEZONE ====================
  String _userTimezone = '';
  String _salonTimezone = '';
  String _openTimeUtc = '';
  String _closeTimeUtc = '';
  // ✅ EDIT MODE: the business's own wall-clock time (BUSINESS timezone)
  TimeOfDay? _openTimeLocal;
  TimeOfDay? _closeTimeLocal;
  // ✅ VIEW MODE: the same hours, business timezone
  TimeOfDay? _openTimeSalonLocal;
  TimeOfDay? _closeTimeSalonLocal;
  // ✅ the same hours on the USER's clock (display reference only)
  TimeOfDay? _openTimeUser;
  TimeOfDay? _closeTimeUser;
  bool _isTimezoneLoaded = false;
  bool _isLoading = true;
  bool _isSaving = false;
  bool _isDeleting = false;
  bool _loadFailed = false;

  // ==================== CURRENCY ====================
  String _dbCurrencyCode = 'LKR';
  String _dbCurrencySymbol = 'Rs.';
  String _salonCurrencyCode = 'LKR';
  String _salonCurrencySymbol = 'Rs.';
  // true when the business already has services / offers / bookings:
  // the currency can not be changed any more (the database enforces it too)
  bool _currencyLocked = false;

  static const List<Map<String, String>> _supportedCurrencies = [
    {'code': 'LKR', 'symbol': 'Rs.', 'name': 'Sri Lankan Rupee'},
    {'code': 'USD', 'symbol': '\$', 'name': 'US Dollar'},
    {'code': 'INR', 'symbol': '₹', 'name': 'Indian Rupee'},
    {'code': 'GBP', 'symbol': '£', 'name': 'British Pound'},
    {'code': 'EUR', 'symbol': '€', 'name': 'Euro'},
    {'code': 'AUD', 'symbol': 'A\$', 'name': 'Australian Dollar'},
    {'code': 'CAD', 'symbol': 'C\$', 'name': 'Canadian Dollar'},
    {'code': 'SGD', 'symbol': 'S\$', 'name': 'Singapore Dollar'},
    {'code': 'AED', 'symbol': 'د.إ', 'name': 'UAE Dirham'},
    {'code': 'MYR', 'symbol': 'RM', 'name': 'Malaysian Ringgit'},
    {'code': 'THB', 'symbol': '฿', 'name': 'Thai Baht'},
    {'code': 'JPY', 'symbol': '¥', 'name': 'Japanese Yen'},
    {'code': 'CNY', 'symbol': '¥', 'name': 'Chinese Yuan'},
    {'code': 'NZD', 'symbol': 'NZ\$', 'name': 'New Zealand Dollar'},
    {'code': 'CHF', 'symbol': 'CHF', 'name': 'Swiss Franc'},
    {'code': 'PKR', 'symbol': '₨', 'name': 'Pakistani Rupee'},
    {'code': 'BDT', 'symbol': '৳', 'name': 'Bangladeshi Taka'},
    {'code': 'NPR', 'symbol': 'रू', 'name': 'Nepalese Rupee'},
  ];

  bool _isConfirmDialogOpen = false;

  // ==================== BUSINESS TYPE (loaded from DB) ====================
  List<Map<String, dynamic>> _businessCategories = [];
  List<Map<String, dynamic>> _businessTypes = []; // all types, flat
  final List<int> _selectedTypeIds = []; // first one = main type
  final Set<int> _expandedCategoryIds = {};
  List<int> _savedTypeIds = []; // as stored in the database
  bool _isLoadingBusinessTypes = true;
  bool _businessTypesLoadFailed = false;

  /// Business type is required, unless the list could not be loaded at all
  /// (then the owner is not blocked from creating the salon).
  bool get _isBusinessTypeValid =>
      _businessTypes.isEmpty || _selectedTypeIds.isNotEmpty;

  // ==================== SPA REVIEW ====================
  bool _nonSexualConfirmed = false;
  XFile? _licenceFile;

  // Facebook / YouTube / TikTok
  final SocialLinksController _social = SocialLinksController();
  String _reviewStatus = 'approved';
  String? _reviewNote;
  String? _licencePath;
  String? _confirmedAt;

  /// True when any selected type needs admin approval (spa / ayurveda).
  bool get _isSpaSelected => _businessTypes.any(
    (t) => t['requires_review'] == true && _selectedTypeIds.contains(t['id']),
  );

  /// Spa / Ayurveda types also need the "non-sexual services" confirmation.
  bool get _needsConfirmation => _businessTypes.any(
    (t) =>
        t['requires_review'] == true &&
        t['review_kind'] != 'health' &&
        _selectedTypeIds.contains(t['id']),
  );

  String? get _selectedBusinessTypeNames {
    final names = <String>[
      for (final id in _selectedTypeIds)
        for (final t in _businessTypes)
          if (t['id'] == id) t['display_name'] as String,
    ];
    return names.isEmpty ? null : names.join(', ');
  }

  /// A spa type that is selected now but was not stored before this save.
  bool get _spaTypeNewlyAdded => _businessTypes.any(
    (t) =>
        t['requires_review'] == true &&
        _selectedTypeIds.contains(t['id']) &&
        !_savedTypeIds.contains(t['id']),
  );

  final supabase = Supabase.instance.client;
  final picker = ImagePicker();

  late bool _isWeb;
  late bool _isDark;

  // ============================================
  // ✅ BACK BUTTON HANDLING (EDIT MODE)
  // ============================================

  String _fmtTod(TimeOfDay? t) => t == null ? '-' : '${t.hour}:${t.minute}';

  /// One string that describes everything the owner can change in edit mode.
  /// Compared with _editSnapshot (taken when edit mode was opened) to know
  /// if there is anything to lose.
  String _formSnapshot() {
    return [
      _nameController.text.trim(),
      _descriptionController.text.trim(),
      _social.snapshot,
      _addressController.text.trim(),
      _provinceController.text.trim(),
      _districtController.text.trim(),
      _cityController.text.trim(),
      _phoneController.text.trim(),
      _phoneIso,
      _emailController.text.trim(),
      _countryIso,
      _selectedTypeIds.join(','),
      '$_nonSexualConfirmed',
      '${_licenceFile != null}',
      '${_latitude ?? ''}',
      '${_longitude ?? ''}',
      _mapUrlController.text.trim(),
      _fmtTod(_openTimeLocal),
      _fmtTod(_closeTimeLocal),
      _salonCurrencyCode,
      '${_logoWebBytes?.length ?? 0}',
      _logoFile?.path ?? '',
      '$_logoRemoved',
      '${_coverWebBytes?.length ?? 0}',
      _coverFile?.path ?? '',
      '$_coverRemoved',
    ].join('|');
  }

  bool get _hasUnsavedChanges =>
      _isEditMode && _formSnapshot() != _editSnapshot;

  /// "Discard changes?" dialog. true = discard, false = keep editing.
  Future<bool> _confirmDiscard() async {
    if (_isDiscardDialogOpen) return false;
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
          'Discard changes?',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontWeight: FontWeight.bold,
            color: isDark ? Colors.white : Colors.black87,
          ),
        ),
        content: Text(
          'If you go back now, the changes you made will be removed.',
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
    return discard == true;
  }

  /// Phone back button, browser back button and the app bar arrow
  /// (edit mode only; view mode leaves the screen normally).
  Future<void> _handleBack() async {
    if (!_isEditMode) {
      if (mounted && !_isDeleting) Navigator.pop(context);
      return;
    }
    // never leave while saving / uploading
    if (_isSaving || _isUploadingLogo || _isUploadingCover) return;
    if (!mounted) return;

    // later steps: previous step, nothing is lost
    if (_currentStep > 0) {
      setState(() => _currentStep--);
      return;
    }

    // first step, nothing changed: back to view mode
    if (!_hasUnsavedChanges) {
      setState(() {
        _isEditMode = false;
        _currentStep = 0;
        _furthestStep = 0;
      });
      return;
    }

    // first step, changes made: ask first
    final discard = await _confirmDiscard();
    if (!mounted) return;
    if (discard) _cancelEditMode();
  }

  /// Cancel (X) button in the app bar
  Future<void> _onCancelPressed() async {
    if (_isSaving) return;
    if (!_hasUnsavedChanges) {
      _cancelEditMode();
      return;
    }
    final discard = await _confirmDiscard();
    if (!mounted) return;
    if (discard) _cancelEditMode();
  }

  // ============================================
  // ✅ TIMEZONE DISPLAY HELPERS (with fallback)
  // ============================================
  String _getSalonTimezoneDisplay() {
    final tz = _salonTimezone.isEmpty ? _kDefaultSalonTimezone : _salonTimezone;
    return tz;
  }

  String _getUserTimezoneDisplay() {
    final tz = _userTimezone.isEmpty ? _kDefaultSalonTimezone : _userTimezone;
    return tz;
  }

  /// ✅ Check if business and user timezones differ
  bool get _isSameTimezone {
    final salonTz = _salonTimezone.isEmpty
        ? _kDefaultSalonTimezone
        : _salonTimezone;
    final userTz = _userTimezone.isEmpty
        ? _kDefaultSalonTimezone
        : _userTimezone;
    return salonTz == userTz;
  }

  /// ✅ A time of the BUSINESS on the USER's clock (display reference only)
  TimeOfDay _salonToUser(TimeOfDay t) {
    if (_isSameTimezone) return t;
    try {
      return TimezoneService.convertTimeOfDayBetweenTimezones(
        t,
        fromTimezone: _getSalonTimezoneDisplay(),
        toTimezone: _getUserTimezoneDisplay(),
      );
    } catch (e) {
      debugPrint('❌ Error in _salonToUser: $e');
      return t;
    }
  }

  /// ✅ NEW: open time must be before close time.
  /// A closing time of 12:00 AM means "open until midnight" (24:00).
  /// (A business that is open past midnight is not supported.)
  bool get _hoursValid {
    final o = _openTimeLocal;
    final c = _closeTimeLocal;
    if (o == null || c == null) return false;
    final openMin = o.hour * 60 + o.minute;
    final closeRaw = c.hour * 60 + c.minute;
    final closeMin = closeRaw == 0 ? 1440 : closeRaw;
    return closeMin > openMin;
  }

  /// ✅ Cleaner symbol lookup
  String _getSymbolForCode(String code) {
    for (final c in _supportedCurrencies) {
      if (c['code'] == code) {
        return c['symbol'] ?? 'Rs.';
      }
    }
    return 'Rs.';
  }

  // ============================================
  // ✅ PHONE: read the number saved in the DB
  //   '+94771234567' → country LK + '771234567'
  //   '0771234567' (old format) → business country + '0771234567'
  // ============================================
  void _applyStoredPhone(String raw) {
    final stored = raw.trim();
    if (stored.isEmpty) {
      _phoneController.text = '';
      _phoneIso = _countryIso;
      return;
    }

    if (stored.startsWith('+')) {
      final digits = stored.replaceAll(RegExp(r'[^0-9]'), '');

      // longest dial code that matches
      String? bestDial;
      for (final c in _supportedDialCodes) {
        final dd = c['dial']!.substring(1);
        if (digits.startsWith(dd) &&
            (bestDial == null || c['dial']!.length > bestDial.length)) {
          bestDial = c['dial'];
        }
      }

      if (bestDial != null) {
        // shared dial code (+1): prefer the business country
        final sameDialIso = _supportedDialCodes.firstWhere(
          (c) => c['iso'] == _countryIso && c['dial'] == bestDial,
          orElse: () =>
              _supportedDialCodes.firstWhere((c) => c['dial'] == bestDial),
        )['iso']!;
        _phoneIso = sameDialIso;
        _phoneController.text = digits.substring(bestDial.length - 1);
        return;
      }
    }

    // old local format
    _phoneIso = _countryIso;
    _phoneController.text = stored;
  }

  @override
  void initState() {
    super.initState();
    _initializeWithTimezone();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _isWeb = context.isWeb;
    _isDark = context.isDarkMode;
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _nameController.dispose();
    _addressController.dispose();
    _provinceController.dispose();
    _districtController.dispose();
    _cityController.dispose();
    _mapUrlController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    _social.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  // ============================================
  // INIT
  // ============================================

  Future<void> _initializeWithTimezone() async {
    try {
      await TimezoneService.initialize();
      final prefs = await SharedPreferences.getInstance();

      _userTimezone =
          prefs.getString(TimezoneService.kUserTimezone) ??
          TimezoneService.getCurrentTimezone();

      // ✅ Fallback if empty
      if (_userTimezone.isEmpty) {
        _userTimezone = _kDefaultSalonTimezone;
        debugPrint('⚠️ User TZ empty → default: $_kDefaultSalonTimezone');
      }

      if (!mounted) return;
      setState(() => _isTimezoneLoaded = true);

      await _loadAllData();
    } catch (e) {
      debugPrint('❌ Error initializing timezone: $e');
      if (mounted) {
        setState(() {
          _userTimezone = _kDefaultSalonTimezone;
          _salonTimezone = _kDefaultSalonTimezone;
          _isTimezoneLoaded = true;
          _isLoading = false;
          _loadFailed = true;
        });
        _showSnackBar('Error loading timezone', Colors.red);
      }
    }
  }

  Future<void> _loadAllData() async {
    if (!mounted) return;
    setState(() {
      _isLoading = true;
      _loadFailed = false;
    });

    try {
      await _loadSalonData();
      // business types list (own try/catch inside: a failure here must
      // not hide the business data)
      await _loadBusinessTypes();
      // province / district / city dropdowns (re-select the saved values)
      await _loadLocationConfig(restoreFromText: true);
      // rating + followers for the profile card
      await _loadViewStats();
      // can the currency still be changed?
      await _loadCurrencyLock();
    } catch (e) {
      debugPrint('❌ Error loading data: $e');
      if (mounted) {
        _loadFailed = true;
        _showSnackBar(
          'Error loading data. Please check your connection.',
          Colors.red,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  /// ✅ NEW: the currency is locked once the business has services, offers
  /// or bookings (all prices depend on it). The database trigger enforces the
  /// same rule; this only gives the owner a clear message BEFORE saving.
  Future<void> _loadCurrencyLock() async {
    try {
      final services = await supabase
          .from('services')
          .select('id')
          .eq('salon_id', widget.salonId)
          .limit(1);
      final appointments = await supabase
          .from('appointments')
          .select('id')
          .eq('salon_id', widget.salonId)
          .limit(1);
      final offers = await supabase
          .from('offers')
          .select('id')
          .eq('salon_id', widget.salonId)
          .eq('discount_type', 'fixed')
          .limit(1);

      if (!mounted) return;
      setState(() {
        _currencyLocked =
            (services as List).isNotEmpty ||
            (appointments as List).isNotEmpty ||
            (offers as List).isNotEmpty;
      });
    } catch (e) {
      // not critical: the database trigger still protects the currency
      debugPrint('⚠️ Could not check currency lock: $e');
    }
  }

  // ============================================
  // ✅ Load business data — .maybeSingle() + explicit "not found"
  // ============================================
  Future<void> _loadSalonData() async {
    final response = await supabase
        .from('salons')
        .select()
        .eq('id', widget.salonId)
        .maybeSingle();

    if (response == null) {
      throw Exception('Business not found');
    }

    _nameController.text = response['name'] ?? '';
    _addressController.text = response['address'] ?? '';
    _emailController.text = response['email'] ?? '';
    _descriptionController.text = response['description'] ?? '';
    _social.load(response);

    _currentLogoUrl = response['logo_url'] as String?;
    _currentCoverUrl = response['cover_url'] as String?;

    // ✅ Business timezone with fallback
    final dbTimezone = response['timezone'] as String?;
    if (dbTimezone != null && dbTimezone.isNotEmpty) {
      _salonTimezone = dbTimezone;
    } else {
      _salonTimezone = _kDefaultSalonTimezone;
      debugPrint('⚠️ Business TZ empty → default: $_kDefaultSalonTimezone');
    }

    // ✅ BUSINESS TYPE (selected id from DB)
    _savedTypeIds = List<int>.from(
      response['business_type_ids'] as List? ?? const [],
    );
    _selectedTypeIds
      ..clear()
      ..addAll(_savedTypeIds);

    // ✅ SPA REVIEW
    _reviewStatus = response['review_status'] as String? ?? 'approved';
    _reviewNote = response['review_note'] as String?;
    _licencePath = response['licence_path'] as String?;
    _confirmedAt = response['non_sexual_confirmed_at'] as String?;
    _nonSexualConfirmed = _confirmedAt != null;
    _licenceFile = null;

    // ✅ LOCATION: country (fallback: from the business timezone)
    final dbCountry = response['country_code']?.toString() ?? '';
    if (dbCountry.isNotEmpty &&
        _supportedDialCodes.any((c) => c['iso'] == dbCountry)) {
      _countryIso = dbCountry;
    } else {
      final iso = TimezoneService.getIsoForTimezone(_salonTimezone);
      _countryIso = _supportedDialCodes.any((c) => c['iso'] == iso)
          ? iso
          : _kDefaultPhoneIso;
    }
    _provinceController.text = response['province']?.toString() ?? '';
    _districtController.text = response['district']?.toString() ?? '';
    _cityController.text = response['city']?.toString() ?? '';

    // ✅ MAP LOCATION (coordinates + link as saved)
    _latitude = (response['latitude'] as num?)?.toDouble();
    _longitude = (response['longitude'] as num?)?.toDouble();
    _mapUrlController.text = response['map_url']?.toString() ?? '';
    _mapUrlError = null;

    // ✅ PHONE (needs _countryIso above for old local numbers)
    _dbPhone = (response['phone'] as String? ?? '').trim();
    _applyStoredPhone(_dbPhone);
    _isPhoneValid = true;
    _isEmailValid = true;

    // ✅ CURRENCY: from DB (fallback to auto-detect if missing)
    final savedCurrencyCode = response['currency_code']?.toString();
    if (savedCurrencyCode != null && savedCurrencyCode.isNotEmpty) {
      _dbCurrencyCode = savedCurrencyCode;
      _dbCurrencySymbol =
          response['currency_symbol']?.toString() ??
          _getSymbolForCode(_dbCurrencyCode);
    } else {
      _dbCurrencyCode = TimezoneService.getCurrencyForTimezone(_salonTimezone);
      _dbCurrencySymbol = TimezoneService.getSymbolForCurrency(_dbCurrencyCode);
    }
    // Working copy for EDIT mode
    _salonCurrencyCode = _dbCurrencyCode;
    _salonCurrencySymbol = _dbCurrencySymbol;

    // ============ TIMES ============
    if (response['open_time'] != null) {
      _openTimeUtc = response['open_time'] as String;
    } else {
      _openTimeUtc = TimezoneService.timeOfDayToUtcWithTimezone(
        const TimeOfDay(hour: 9, minute: 0),
        _salonTimezone,
      );
    }
    if (response['close_time'] != null) {
      _closeTimeUtc = response['close_time'] as String;
    } else {
      _closeTimeUtc = TimezoneService.timeOfDayToUtcWithTimezone(
        const TimeOfDay(hour: 18, minute: 0),
        _salonTimezone,
      );
    }

    // ✅ VIEW MODE: UTC → business timezone
    _openTimeSalonLocal = TimezoneService.utcToTimeOfDayWithTimezone(
      _openTimeUtc,
      _salonTimezone,
    );
    _closeTimeSalonLocal = TimezoneService.utcToTimeOfDayWithTimezone(
      _closeTimeUtc,
      _salonTimezone,
    );

    // ✅ EDIT MODE: UTC → business timezone (the hours are edited in the
    // BUSINESS's own time, not in the time of the person who edits)
    _openTimeLocal = TimezoneService.utcToTimeOfDayWithTimezone(
      _openTimeUtc,
      _salonTimezone,
    );
    _closeTimeLocal = TimezoneService.utcToTimeOfDayWithTimezone(
      _closeTimeUtc,
      _salonTimezone,
    );

    // ✅ display reference: the same hours on the user's clock
    _openTimeUser = TimezoneService.utcToTimeOfDayWithTimezone(
      _openTimeUtc,
      _userTimezone,
    );
    _closeTimeUser = TimezoneService.utcToTimeOfDayWithTimezone(
      _closeTimeUtc,
      _userTimezone,
    );
  }

  // ============================================
  // MODE SWITCHING
  // ============================================

  void _enterEditMode() {
    setState(() {
      _isEditMode = true;
      _currentStep = 0;
      _furthestStep = 0;

      // ✅ Re-sync times: UTC → BUSINESS timezone (fresh)
      _openTimeLocal = TimezoneService.utcToTimeOfDayWithTimezone(
        _openTimeUtc,
        _salonTimezone,
      );
      _closeTimeLocal = TimezoneService.utcToTimeOfDayWithTimezone(
        _closeTimeUtc,
        _salonTimezone,
      );

      // ✅ Preserve DB currency (don't auto-overwrite!)
      _salonCurrencyCode = _dbCurrencyCode;
      _salonCurrencySymbol = _dbCurrencySymbol;

      // ✅ remember how the form looked when edit mode was opened
      // (used to know if there are unsaved changes on back)
      _editSnapshot = _formSnapshot();
    });
  }

  void _cancelEditMode() {
    setState(() {
      _isEditMode = false;
      _currentStep = 0;
      _furthestStep = 0;
      // the discarded edits of the images must not leak into the next edit
      _logoFile = null;
      _logoWebBytes = null;
      _coverFile = null;
      _coverWebBytes = null;
      _logoRemoved = false;
      _coverRemoved = false;
    });
    _loadAllData();
  }

  // ============================================
  // VALIDATION
  // ============================================

  void _validatePhone(String value) {
    setState(() {
      if (value.trim().isEmpty) {
        _isPhoneValid = true;
      } else {
        final national = _extractNational(value);
        _isPhoneValid = _isNationalNumberValid(national);
      }
    });
  }

  void _validateEmail(String value) {
    setState(() {
      if (value.isEmpty) {
        _isEmailValid = true;
      } else {
        final emailRegex = RegExp(
          r'^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$',
        );
        _isEmailValid = emailRegex.hasMatch(value);
      }
    });
  }

  bool _canProceedFromStep(int step) {
    switch (step) {
      case 0:
        // Basic + social links
        return _isBusinessTypeValid &&
            (!_needsConfirmation || _nonSexualConfirmed) &&
            (!_isSpaSelected || _licenceFile != null || _licencePath != null) &&
            _nameController.text.trim().isNotEmpty &&
            _social.isValid;
      case 1:
        // Location + contact: city is required, the rest only if given
        return _cityController.text.trim().isNotEmpty &&
            _mapUrlError == null &&
            _isPhoneValid &&
            _isEmailValid;
      case 2:
        // ✅ open time must be before close time
        return _hoursValid;
      default:
        return true;
    }
  }

  String _stepRequirementMessage(int step) {
    switch (step) {
      case 0:
        if (_needsConfirmation && !_nonSexualConfirmed) {
          return 'Please tick the confirmation for spa businesses';
        }
        if (_isSpaSelected && _licenceFile == null && _licencePath == null) {
          return 'Please upload your business registration copy';
        }
        if (!_social.isValid) return 'Please correct the social links';
        return 'Please select a business type and enter a business name';
      case 1:
        return 'Please enter the city (and a valid phone, email and map link if provided)';
      case 2:
        return 'Close time must be after open time';
      default:
        return '';
    }
  }

  void _goToStep(int step) {
    setState(() {
      _currentStep = step;
      if (step > _furthestStep) _furthestStep = step;
    });
  }

  /// Digits the user typed WITHOUT country code and WITHOUT leading 0.
  ///   '0771234567'     → '771234567'
  ///   '077 123 4567'   → '771234567'
  ///   '+94771234567'   → '771234567'
  ///   '0094771234567'  → '771234567'
  String _extractNational(String raw) {
    final trimmed = raw.trim();
    var digits = trimmed.replaceAll(RegExp(r'[^0-9]'), '');

    if (trimmed.startsWith('+') || trimmed.startsWith('00')) {
      if (trimmed.startsWith('00') && digits.length >= 2) {
        digits = digits.substring(2);
      }
      final dialDigits = _currentDial.substring(1);
      if (digits.startsWith(dialDigits)) {
        digits = digits.substring(dialDigits.length);
      }
      return digits;
    }

    // Italian landlines keep the leading 0 after +39
    if (digits.startsWith('0') && _phoneIso != 'IT') {
      digits = digits.substring(1);
    }
    return digits;
  }

  /// Final E.164 value for the DB (e.g. +94771234567). null if empty.
  String? _buildE164() {
    final national = _extractNational(_phoneController.text);
    if (national.isEmpty) return null;
    return '$_currentDial$national';
  }

  /// Number with the country code is valid?
  bool _isNationalNumberValid(String national) {
    if (national.isEmpty) return true; // optional field
    final dialDigits = _currentDial.substring(1);
    if (_phoneIso == 'LK') {
      // Sri Lanka: 9 digits after +94 (e.g. 771234567)
      return national.length == 9;
    }
    // Generic: E.164 allows max 15 digits in total
    return national.length >= 6 &&
        national.length <= 14 &&
        (dialDigits.length + national.length) <= 15;
  }

  /// If the user types / pastes a number that starts with '+', switch the
  /// selected country automatically (longest dial code match).
  void _handlePhoneChanged(String value) {
    final trimmed = value.trim();
    if (trimmed.startsWith('+')) {
      final digits = trimmed.replaceAll(RegExp(r'[^0-9]'), '');
      final sorted = [..._supportedDialCodes]
        ..sort((a, b) => b['dial']!.length.compareTo(a['dial']!.length));

      for (final c in sorted) {
        final dialDigits = c['dial']!.substring(1);
        if (digits.startsWith(dialDigits)) {
          final rest = digits.substring(dialDigits.length);
          // For shared dial codes (+1) keep the current selection
          final keepCurrent =
              _currentDial == c['dial'] && _phoneIso != c['iso'];
          setState(() {
            if (!keepCurrent) _phoneIso = c['iso']!;
          });
          _phoneController.value = TextEditingValue(
            text: rest,
            selection: TextSelection.collapsed(offset: rest.length),
          );
          break;
        }
      }
    }
    _validatePhone(_phoneController.text);
  }

  void _showDialCodePicker() {
    _showCountryPicker(
      title: 'Select Country Code',
      selectedIso: _phoneIso,
      showDial: true,
      onSelected: (iso) {
        setState(() => _phoneIso = iso);
        _validatePhone(_phoneController.text);
      },
    );
  }

  void _showAddressCountryPicker() {
    _showCountryPicker(
      title: 'Select Country',
      selectedIso: _countryIso,
      showDial: false,
      onSelected: (iso) {
        if (iso == _countryIso) return;
        setState(() {
          _countryIso = iso;
          // phone empty නම් phone code එකත් country එකත් එක්ක sync කරන්න
          if (_phoneController.text.trim().isEmpty) _phoneIso = iso;
        });
        // old province / district / city belong to the old country
        _onCountryChanged();
      },
    );
  }

  /// Generic searchable country picker (used for dial code AND address country)
  void _showCountryPicker({
    required String title,
    required String selectedIso,
    required bool showDial,
    required void Function(String iso) onSelected,
  }) {
    final isDark = _isDark;
    String query = '';

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final q = query.trim().toLowerCase();
          final list = _supportedDialCodes.where((c) {
            if (q.isEmpty) return true;
            return c['name']!.toLowerCase().contains(q) ||
                c['dial']!.contains(q) ||
                c['iso']!.toLowerCase() == q;
          }).toList();

          return SafeArea(
            child: Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.of(ctx).viewInsets.bottom,
              ),
              child: SizedBox(
                height: MediaQuery.of(ctx).size.height * 0.7,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        title,
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          color: isDark ? Colors.white : Colors.black87,
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: TextField(
                        style: TextStyle(
                          color: isDark ? Colors.white : Colors.black87,
                        ),
                        onChanged: (v) => setSheetState(() => query = v),
                        decoration: InputDecoration(
                          hintText: showDial
                              ? 'Search country or code'
                              : 'Search country',
                          hintStyle: TextStyle(
                            color: isDark ? Colors.white70 : Colors.grey,
                          ),
                          prefixIcon: Icon(
                            Icons.search,
                            color: isDark ? Colors.white70 : Colors.grey,
                          ),
                          filled: true,
                          fillColor: isDark
                              ? const Color(0xFF2A2A2A)
                              : Colors.grey[100],
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: ListView.builder(
                        itemCount: list.length,
                        itemBuilder: (_, i) {
                          final c = list[i];
                          final selected = c['iso'] == selectedIso;
                          return ListTile(
                            leading: Text(
                              c['flag']!,
                              style: const TextStyle(fontSize: 24),
                            ),
                            title: Text(
                              c['name']!,
                              style: TextStyle(
                                color: isDark ? Colors.white : Colors.black87,
                                fontWeight: selected
                                    ? FontWeight.w700
                                    : FontWeight.normal,
                              ),
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (showDial)
                                  Text(
                                    c['dial']!,
                                    style: TextStyle(
                                      color: isDark
                                          ? Colors.white70
                                          : Colors.grey[700],
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                if (selected) ...[
                                  const SizedBox(width: 8),
                                  const Icon(
                                    Icons.check_circle,
                                    color: AppTheme.primary,
                                    size: 20,
                                  ),
                                ],
                              ],
                            ),
                            onTap: () {
                              Navigator.pop(sheetContext);
                              onSelected(c['iso']!);
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  // ============================================
  // IMAGE FUNCTIONS
  // ============================================

  Future<void> _pickLogo() async {
    try {
      final XFile? pickedFile = await picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 1600,
        maxHeight: 1600,
        imageQuality: 90,
      );
      if (pickedFile == null) return;

      if (kIsWeb) {
        final rawBytes = await pickedFile.readAsBytes();
        final compressed = await compressAvatarBytes(rawBytes);
        if (!mounted) return;
        setState(() {
          _logoWebBytes = compressed;
          _logoFile = null;
          _logoRemoved = false;
        });
      } else {
        final croppedFile = await ImageCropper().cropImage(
          sourcePath: pickedFile.path,
          aspectRatio: const CropAspectRatio(ratioX: 1, ratioY: 1),
          uiSettings: [
            AndroidUiSettings(
              toolbarTitle: 'Crop Logo',
              toolbarColor: AppTheme.primary,
              toolbarWidgetColor: Colors.white,
              initAspectRatio: CropAspectRatioPreset.square,
              lockAspectRatio: true,
            ),
            IOSUiSettings(title: 'Crop Logo', aspectRatioLockEnabled: true),
          ],
        );
        if (croppedFile != null) {
          final rawBytes = await File(croppedFile.path).readAsBytes();
          final compressed = await compressAvatarBytes(rawBytes);
          if (!mounted) return;
          setState(() {
            _logoWebBytes = compressed;
            _logoFile = null;
            _logoRemoved = false;
          });
        }
      }
    } catch (e) {
      debugPrint('❌ Error picking logo: $e');
      if (mounted) _showSnackBar('Error picking logo', Colors.red);
    }
  }

  Future<void> _takeLogoPhoto() async {
    try {
      final XFile? pickedFile = await picker.pickImage(
        source: ImageSource.camera,
        maxWidth: 1600,
        maxHeight: 1600,
        imageQuality: 90,
      );
      if (pickedFile == null) return;

      if (kIsWeb) {
        final rawBytes = await pickedFile.readAsBytes();
        final compressed = await compressAvatarBytes(rawBytes);
        if (!mounted) return;
        setState(() {
          _logoWebBytes = compressed;
          _logoFile = null;
          _logoRemoved = false;
        });
      } else {
        final croppedFile = await ImageCropper().cropImage(
          sourcePath: pickedFile.path,
          aspectRatio: const CropAspectRatio(ratioX: 1, ratioY: 1),
          uiSettings: [
            AndroidUiSettings(
              toolbarTitle: 'Crop Logo',
              toolbarColor: AppTheme.primary,
              toolbarWidgetColor: Colors.white,
              lockAspectRatio: true,
            ),
            IOSUiSettings(title: 'Crop Logo', aspectRatioLockEnabled: true),
          ],
        );
        if (croppedFile != null) {
          final rawBytes = await File(croppedFile.path).readAsBytes();
          final compressed = await compressAvatarBytes(rawBytes);
          if (!mounted) return;
          setState(() {
            _logoWebBytes = compressed;
            _logoFile = null;
            _logoRemoved = false;
          });
        }
      }
    } catch (e) {
      debugPrint('❌ Error taking logo photo: $e');
      if (mounted) _showSnackBar('Error taking photo', Colors.red);
    }
  }

  void _removeLogo() {
    setState(() {
      _logoFile = null;
      _logoWebBytes = null;
      _currentLogoUrl = null;
      _logoRemoved = true;
    });
  }

  Future<void> _pickCover() async {
    try {
      final XFile? pickedFile = await picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 2400,
        maxHeight: 1350,
        imageQuality: 90,
      );
      if (pickedFile == null) return;

      if (kIsWeb) {
        final rawBytes = await pickedFile.readAsBytes();
        final compressed = await compressCoverBytes(rawBytes);
        if (!mounted) return;
        setState(() {
          _coverWebBytes = compressed;
          _coverFile = null;
          _coverRemoved = false;
        });
      } else {
        final croppedFile = await ImageCropper().cropImage(
          sourcePath: pickedFile.path,
          aspectRatio: const CropAspectRatio(ratioX: 16, ratioY: 9),
          uiSettings: [
            AndroidUiSettings(
              toolbarTitle: 'Crop Cover',
              toolbarColor: AppTheme.primary,
              toolbarWidgetColor: Colors.white,
              initAspectRatio: CropAspectRatioPreset.ratio16x9,
              lockAspectRatio: true,
            ),
            IOSUiSettings(title: 'Crop Cover', aspectRatioLockEnabled: true),
          ],
        );
        if (croppedFile != null) {
          final rawBytes = await File(croppedFile.path).readAsBytes();
          final compressed = await compressCoverBytes(rawBytes);
          if (!mounted) return;
          setState(() {
            _coverWebBytes = compressed;
            _coverFile = null;
            _coverRemoved = false;
          });
        }
      }
    } catch (e) {
      debugPrint('❌ Error picking cover: $e');
      if (mounted) _showSnackBar('Error picking cover', Colors.red);
    }
  }

  Future<void> _takeCoverPhoto() async {
    try {
      final XFile? pickedFile = await picker.pickImage(
        source: ImageSource.camera,
        maxWidth: 2400,
        maxHeight: 1350,
        imageQuality: 90,
      );
      if (pickedFile == null) return;

      if (kIsWeb) {
        final rawBytes = await pickedFile.readAsBytes();
        final compressed = await compressCoverBytes(rawBytes);
        if (!mounted) return;
        setState(() {
          _coverWebBytes = compressed;
          _coverFile = null;
          _coverRemoved = false;
        });
      } else {
        final croppedFile = await ImageCropper().cropImage(
          sourcePath: pickedFile.path,
          aspectRatio: const CropAspectRatio(ratioX: 16, ratioY: 9),
          uiSettings: [
            AndroidUiSettings(
              toolbarTitle: 'Crop Cover',
              toolbarColor: AppTheme.primary,
              toolbarWidgetColor: Colors.white,
              lockAspectRatio: true,
            ),
            IOSUiSettings(title: 'Crop Cover', aspectRatioLockEnabled: true),
          ],
        );
        if (croppedFile != null) {
          final rawBytes = await File(croppedFile.path).readAsBytes();
          final compressed = await compressCoverBytes(rawBytes);
          if (!mounted) return;
          setState(() {
            _coverWebBytes = compressed;
            _coverFile = null;
            _coverRemoved = false;
          });
        }
      }
    } catch (e) {
      debugPrint('❌ Error taking cover photo: $e');
      if (mounted) _showSnackBar('Error taking photo', Colors.red);
    }
  }

  void _removeCover() {
    setState(() {
      _coverFile = null;
      _coverWebBytes = null;
      _currentCoverUrl = null;
      _coverRemoved = true;
    });
  }

  // ============================================
  // ✅ Upload with throw on error (no silent failure)
  // ============================================

  Future<String?> _uploadLogo() async {
    final userId = supabase.auth.currentUser?.id;
    if (userId == null) throw Exception('Not logged in');
    final filePath = 'salons/$userId/${widget.salonId}/logo.jpg';

    if (_logoFile == null && _logoWebBytes == null) {
      // the file is deleted after the database update succeeds
      if (_logoRemoved) return null;
      return _currentLogoUrl;
    }

    if (mounted) setState(() => _isUploadingLogo = true);
    try {
      if (_logoWebBytes != null) {
        await supabase.storage
            .from('salon-images')
            .uploadBinary(
              filePath,
              _logoWebBytes!,
              fileOptions: const FileOptions(
                upsert: true,
                contentType: 'image/jpeg',
              ),
            );
      } else if (_logoFile != null) {
        await supabase.storage
            .from('salon-images')
            .upload(
              filePath,
              _logoFile!,
              fileOptions: const FileOptions(
                upsert: true,
                contentType: 'image/jpeg',
              ),
            );
      } else {
        return _currentLogoUrl;
      }

      final baseUrl = supabase.storage
          .from('salon-images')
          .getPublicUrl(filePath);
      return '$baseUrl?t=${DateTime.now().millisecondsSinceEpoch}';
    } catch (e) {
      debugPrint('❌ Error uploading logo: $e');
      rethrow;
    } finally {
      if (mounted) setState(() => _isUploadingLogo = false);
    }
  }

  Future<String?> _uploadCover() async {
    final userId = supabase.auth.currentUser?.id;
    if (userId == null) throw Exception('Not logged in');
    final filePath = 'salons/$userId/${widget.salonId}/cover.jpg';

    if (_coverFile == null && _coverWebBytes == null) {
      // the file is deleted after the database update succeeds
      if (_coverRemoved) return null;
      return _currentCoverUrl;
    }

    if (mounted) setState(() => _isUploadingCover = true);
    try {
      if (_coverWebBytes != null) {
        await supabase.storage
            .from('salon-images')
            .uploadBinary(
              filePath,
              _coverWebBytes!,
              fileOptions: const FileOptions(
                upsert: true,
                contentType: 'image/jpeg',
              ),
            );
      } else if (_coverFile != null) {
        await supabase.storage
            .from('salon-images')
            .upload(
              filePath,
              _coverFile!,
              fileOptions: const FileOptions(
                upsert: true,
                contentType: 'image/jpeg',
              ),
            );
      } else {
        return _currentCoverUrl;
      }

      final baseUrl = supabase.storage
          .from('salon-images')
          .getPublicUrl(filePath);
      return '$baseUrl?t=${DateTime.now().millisecondsSinceEpoch}';
    } catch (e) {
      debugPrint('❌ Error uploading cover: $e');
      rethrow;
    } finally {
      if (mounted) setState(() => _isUploadingCover = false);
    }
  }

  // ============================================
  // SAVE / UPDATE
  // ============================================

  Future<void> _onSavePressed() async {
    for (int step = 0; step <= 3; step++) {
      if (!_canProceedFromStep(step)) {
        _goToStep(step);
        _showSnackBar(_stepRequirementMessage(step), Colors.orange);
        return;
      }
    }

    if (_isConfirmDialogOpen) return;
    _isConfirmDialogOpen = true;

    // bookings that the NEW hours would leave outside the business hours
    final hoursWarning = await _buildHoursImpactWarning();
    if (!mounted) {
      _isConfirmDialogOpen = false;
      return;
    }

    final confirmed = await showCustomAlert(
      context: context,
      title: "Save Changes?",
      message:
          '$hoursWarning'
          'Do you want to save changes to "${_nameController.text.trim()}"?',
      isError: false,
      buttonText: "Save",
      buttonIcon: Icons.save,
      showCancelButton: true,
      cancelButtonText: "Cancel",
    );

    _isConfirmDialogOpen = false;

    if (!mounted) return;
    if (confirmed != true) return;

    await _performUpdateSalon();
  }

  /// "9:05 AM" from salon-local minutes
  String _fmtLocalMin(int m) {
    final h24 = (m ~/ 60) % 24;
    final min = m % 60;
    final h12 = h24 % 12 == 0 ? 12 : h24 % 12;
    final ap = h24 < 12 ? 'AM' : 'PM';
    return '$h12:${min.toString().padLeft(2, '0')} $ap';
  }

  /// Read only: which upcoming bookings would be outside the NEW business
  /// hours? Nothing is changed here. The bookings stay as they are; the
  /// customers and the salon are told after saving (the owner can then move,
  /// reassign or cancel them). A failure here never blocks saving.
  Future<String> _buildHoursImpactWarning() async {
    try {
      if (_openTimeLocal == null || _closeTimeLocal == null) return '';
      final newOpen = TimezoneService.timeOfDayToUtcWithTimezone(
        _openTimeLocal!,
        _salonTimezone,
      );
      final newClose = TimezoneService.timeOfDayToUtcWithTimezone(
        _closeTimeLocal!,
        _salonTimezone,
      );
      // nothing changed → nothing to check
      if (newOpen == _openTimeUtc && newClose == _closeTimeUtc) return '';

      final rows = await supabase.rpc(
        'get_salon_hours_affected_appointments',
        params: {
          'p_salon_id': widget.salonId,
          'p_new_open': newOpen,
          'p_new_close': newClose,
        },
      );
      final list = (rows as List?) ?? const [];
      if (list.isEmpty) return '';

      final b = StringBuffer(
        '⚠️ ${list.length} upcoming booking(s) will be outside the new '
        'business hours.\n'
        'They are NOT cancelled or moved. The customers and your staff will '
        'be told, and you can move, reassign or cancel them.\n\n',
      );
      for (final r in list.take(6)) {
        final m = Map<String, dynamic>.from(r as Map);
        final barber = (m['barber_name'] ?? '').toString();
        b.writeln(
          '• ${m['appointment_date']} '
          '${_fmtLocalMin((m['start_min'] as num).toInt())}-'
          '${_fmtLocalMin((m['end_min'] as num).toInt())}'
          '${barber.isEmpty ? '' : ' · $barber'}',
        );
      }
      if (list.length > 6) b.writeln('• … and ${list.length - 6} more');
      b.writeln();
      return b.toString();
    } catch (e) {
      debugPrint('⚠️ Could not check bookings for the new hours: $e');
      return '';
    }
  }

  Future<void> _performUpdateSalon() async {
    if (!mounted) return;
    setState(() => _isSaving = true);

    try {
      final userId = supabase.auth.currentUser?.id;
      if (userId == null) throw Exception('Not logged in');

      if (_openTimeLocal == null || _closeTimeLocal == null) {
        throw Exception('Business hours are not set');
      }

      // ✅ Handle image upload failures gracefully
      bool imageUploadFailed = false;
      String? logoUrl;
      String? coverUrl;

      try {
        logoUrl = await _uploadLogo();
      } catch (e) {
        debugPrint('❌ Logo upload failed: $e');
        logoUrl = _currentLogoUrl; // Keep existing
        imageUploadFailed = true;
      }

      try {
        coverUrl = await _uploadCover();
      } catch (e) {
        debugPrint('❌ Cover upload failed: $e');
        coverUrl = _currentCoverUrl; // Keep existing
        imageUploadFailed = true;
      }

      // ✅ The hours are the BUSINESS's own wall-clock time: convert them to
      // UTC with the business timezone (no user-timezone step in between).
      final openTimeUtc = TimezoneService.timeOfDayToUtcWithTimezone(
        _openTimeLocal!,
        _salonTimezone,
      );
      final closeTimeUtc = TimezoneService.timeOfDayToUtcWithTimezone(
        _closeTimeLocal!,
        _salonTimezone,
      );

      String? newLicencePath;
      if (_isSpaSelected && _licenceFile != null) {
        try {
          newLicencePath = await uploadSpaLicence(
            widget.salonId,
            _licenceFile!,
          );
        } catch (e) {
          debugPrint('❌ Licence upload failed: $e');
          imageUploadFailed = true;
        }
      }

      final updateData = {
        'name': _nameController.text.trim(),
        ..._social.toColumns(),
        'business_type_ids': _selectedTypeIds,
        // address stays exactly as typed
        'address': _nullIfEmpty(_addressController.text),
        // structured location (used for filters)
        'country_code': _countryIso,
        // map location (coordinates + optional link). The link is checked
        // again by the database trigger validate_salon_map_url.
        'latitude': _latitudeForSave,
        'longitude': _longitudeForSave,
        'map_url': _mapUrlForSave(),
        'province': _nullIfEmpty(_titleCase(_provinceController.text)),
        'district': _nullIfEmpty(_titleCase(_districtController.text)),
        'city': _nullIfEmpty(_titleCase(_cityController.text)),
        // phone is saved in E.164 format (+94771234567) or null
        'phone': _buildE164(),
        'email': _emailController.text.trim().isEmpty
            ? null
            : _emailController.text.trim(),
        'description': _descriptionController.text.trim().isEmpty
            ? null
            : _descriptionController.text.trim(),
        'logo_url': logoUrl,
        'cover_url': coverUrl,
        'open_time': openTimeUtc,
        'close_time': closeTimeUtc,
        // unchanged: the database refuses a timezone change once the
        // business has schedules or bookings
        'timezone': _salonTimezone,
        'currency_code': _salonCurrencyCode,
        'currency_symbol': _salonCurrencySymbol,
        // (updated_at is set by the database trigger)
        'licence_path': ?newLicencePath,
        if (_needsConfirmation && _nonSexualConfirmed && _confirmedAt == null)
          'non_sexual_confirmed_at': DateTime.now().toUtc().toIso8601String(),
      };

      final saved = await supabase
          .from('salons')
          .update(updateData)
          .eq('id', widget.salonId)
          .select('review_status')
          .single();

      // saved: now it is safe to delete the images the owner removed
      final removedImages = [
        if (_logoRemoved && logoUrl == null)
          'salons/$userId/${widget.salonId}/logo.jpg',
        if (_coverRemoved && coverUrl == null)
          'salons/$userId/${widget.salonId}/cover.jpg',
      ];
      if (removedImages.isNotEmpty) {
        try {
          await supabase.storage.from('salon-images').remove(removedImages);
        } catch (e) {
          debugPrint('⚠️ Could not delete old images: $e');
        }
      }

      if (!mounted) return;

      final reviewLine = saved['review_status'] == 'pending'
          ? '\n\n⏳ Sent for review. Customers can see it after approval.'
          : _spaTypeNewlyAdded
          ? '\n\n⏳ Customers will see those services after we approve them. '
                'Your other services stay visible.'
          : '';

      // ✅ Show success dialog (with image warning if uploads failed)
      final imageWarning = imageUploadFailed
          ? '\n\n⚠️ Note: Some images failed to upload. You can retry from Edit mode.'
          : '';

      final userTimeLine = _isSameTimezone
          ? ''
          : '\n🕐 Your time: ${_salonToUser(_openTimeLocal!).format(context)} - ${_salonToUser(_closeTimeLocal!).format(context)} ($_userTimezone)';

      await showCustomAlert(
        context: context,
        title: "✅ Business Updated!",
        message:
            "${_nameController.text.trim()} has been updated successfully.\n\n"
            "🕐 Business time: ${_openTimeLocal!.format(context)} - ${_closeTimeLocal!.format(context)} ($_salonTimezone)"
            "$userTimeLine$imageWarning$reviewLine",
        isError: false,
      );

      if (!mounted) return;

      // ✅ Return to VIEW mode
      setState(() {
        _isEditMode = false;
        _currentStep = 0;
        _furthestStep = 0;
        // saved: the picked images are now stored, clear the pending ones
        _logoFile = null;
        _logoWebBytes = null;
        _coverFile = null;
        _coverWebBytes = null;
        _logoRemoved = false;
        _coverRemoved = false;
      });

      await _loadAllData();
    } catch (e) {
      debugPrint('❌ Error updating business: $e');
      if (!mounted) return;

      String msg = listingErrorMessage(e);
      if (e is PostgrestException) {
        if (e.message.contains('Currency can not be changed')) {
          // put the screen back to what the database has
          setState(() {
            _salonCurrencyCode = _dbCurrencyCode;
            _salonCurrencySymbol = _dbCurrencySymbol;
            _currencyLocked = true;
          });
          msg =
              'The currency can not be changed because this business already has services, offers or bookings. It was reset.';
        } else if (e.message.contains('Timezone can not be changed')) {
          msg =
              'The business timezone can not be changed after schedules or bookings exist.';
        }
      }
      _showSnackBar(msg, Colors.red);
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  // ============================================
  // DELETE
  // ============================================

  Future<void> _deleteSalon() async {
    final isDark = _isDark;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            const Icon(
              Icons.warning_amber_rounded,
              color: Colors.red,
              size: 28,
            ),
            const SizedBox(width: 12),
            Text(
              'Delete Business',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: isDark ? Colors.white : Colors.black87,
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              "Are you sure you want to delete '${_nameController.text.trim()}'?",
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w500,
                color: isDark ? Colors.white : Colors.black87,
              ),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.red.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '⚠️ This will also delete:',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: isDark ? Colors.red[300] : Colors.red,
                    ),
                  ),
                  const SizedBox(height: 8),
                  _buildDeleteBullet('All appointments', isDark),
                  _buildDeleteBullet('All services', isDark),
                  _buildDeleteBullet('All staff', isDark),
                  _buildDeleteBullet('All reviews', isDark),
                  _buildDeleteBullet('All pricing variants', isDark),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'This action cannot be undone!',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: isDark ? Colors.red[300] : Colors.red,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(
              'Cancel',
              style: TextStyle(
                fontSize: 16,
                color: isDark ? Colors.white60 : Colors.black87,
              ),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            ),
            child: const Text(
              'Delete Permanently',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );

    if (confirmed != true) return;
    if (!mounted) return;

    setState(() => _isDeleting = true);
    try {
      // delete the business first; images are removed only if that worked
      final deleted = await supabase
          .from('salons')
          .delete()
          .eq('id', widget.salonId)
          .select('id');

      // no error but no row: not allowed (RLS) or already gone
      if (deleted.isEmpty) {
        if (mounted) {
          _showSnackBar('Could not delete this business', Colors.red);
        }
        return;
      }

      final userId = supabase.auth.currentUser?.id;
      if (userId != null) {
        try {
          await supabase.storage.from('salon-images').remove([
            'salons/$userId/${widget.salonId}/logo.jpg',
            'salons/$userId/${widget.salonId}/cover.jpg',
          ]);
        } catch (e) {
          debugPrint('⚠️ Could not delete business images: $e');
        }
      }

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('✅ Business deleted successfully'),
          backgroundColor: Colors.green,
        ),
      );
      Navigator.pop(context, true);
    } catch (e) {
      debugPrint('❌ Error deleting business: $e');
      if (mounted) _showSnackBar('Error deleting business', Colors.red);
    } finally {
      if (mounted) setState(() => _isDeleting = false);
    }
  }

  Widget _buildDeleteBullet(String text, bool isDark) {
    return Text(
      '• $text',
      style: TextStyle(
        fontSize: 13,
        color: isDark ? Colors.white70 : Colors.black87,
      ),
    );
  }

  // ============================================
  // SHARED WIDGETS
  // ============================================

  // Widget _buildStepHeader(String title, String subtitle) {
  //   final isDark = _isDark;
  //   return Padding(
  //     padding: const EdgeInsets.only(bottom: 16),
  //     child: Column(
  //       crossAxisAlignment: CrossAxisAlignment.start,
  //       children: [
  //         Text(
  //           'STEP ${_currentStep + 1} OF $_totalSteps',
  //           style: const TextStyle(
  //             fontSize: 12,
  //             fontWeight: FontWeight.w700,
  //             color: AppTheme.primary,
  //             letterSpacing: 1.2,
  //           ),
  //         ),
  //         const SizedBox(height: 6),
  //         Text(
  //           title,
  //           style: TextStyle(
  //             fontSize: 20,
  //             fontWeight: FontWeight.bold,
  //             color: isDark ? Colors.white : Colors.black87,
  //           ),
  //         ),
  //         const SizedBox(height: 4),
  //         Text(
  //           subtitle,
  //           style: TextStyle(
  //             fontSize: 13,
  //             color: isDark ? Colors.white60 : Colors.grey[600],
  //           ),
  //         ),
  //       ],
  //     ),
  //   );
  // }

  Widget _buildInfoBanner(String message, IconData icon, Color color) {
    final isDark = _isDark;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.15 : 0.08),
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
                color: isDark ? Colors.white70 : Colors.grey[800],
              ),
            ),
          ),
        ],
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
    bool isEmail = false,
    bool rebuildOnChange = false,
  }) {
    final isDark = _isDark;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: TextFormField(
        controller: controller,
        style: TextStyle(color: isDark ? Colors.white : Colors.black87),
        keyboardType: keyboardType,
        maxLines: maxLines,
        onChanged: (value) {
          if (isEmail) _validateEmail(value);
          // Continue button state (required fields) refresh
          if (rebuildOnChange) setState(() {});
        },
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          hintStyle: TextStyle(color: isDark ? Colors.white70 : Colors.grey),
          prefixIcon: Icon(icon, color: isDark ? Colors.white70 : Colors.grey),
          errorText: isEmail && !_isEmailValid && controller.text.isNotEmpty
              ? 'Enter valid email address'
              : null,
          errorStyle: TextStyle(color: isDark ? Colors.red[300] : Colors.red),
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
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 10,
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
          fillColor: isDark ? const Color(0xFF2A2A2A) : Colors.white,
          filled: true,
        ),
      ),
    );
  }

  // ============================================
  // VIEW MODE — business profile
  //
  // Same design as the customer's salon profile screen (cover, logo, info
  // card, about, contact) but WITHOUT the customer actions: no booking,
  // no VIP booking, no follow, no WhatsApp. The Service Menu is the same
  // ServiceMenuEditor the owner dashboard uses, so services can be added /
  // edited right here. The Edit button opens the edit forms (wizard).
  // ============================================

  String _dash(String v) => v.trim().isEmpty ? '—' : v.trim();

  bool _isOpenNow() {
    final open = _openTimeSalonLocal;
    final close = _closeTimeSalonLocal;
    if (open == null || close == null) return false;
    try {
      final tz = _salonTimezone.isNotEmpty
          ? _salonTimezone
          : _kDefaultSalonTimezone;
      final now = TimezoneService.getNowInTimezone(tz);
      final nowMinutes = now.hour * 60 + now.minute;
      final openMinutes = open.hour * 60 + open.minute;
      final closeMinutes = close.hour * 60 + close.minute;
      if (closeMinutes < openMinutes) {
        return nowMinutes >= openMinutes || nowMinutes <= closeMinutes;
      }
      return nowMinutes >= openMinutes && nowMinutes <= closeMinutes;
    } catch (e) {
      debugPrint('Error checking open status: $e');
      return false;
    }
  }

  /// rating + followers shown in the info card
  Future<void> _loadViewStats() async {
    try {
      final reviews = await supabase
          .from('reviews')
          .select('overall_rating')
          .eq('salon_id', widget.salonId)
          .eq('status', 'published');

      final followers = await supabase
          .from('salon_followers')
          .select('id')
          .eq('salon_id', widget.salonId);

      if (!mounted) return;

      double total = 0;
      for (final r in reviews) {
        total += (r['overall_rating'] as num?)?.toDouble() ?? 0;
      }

      setState(() {
        _totalReviews = reviews.length;
        _averageRating = reviews.isEmpty ? 0 : total / reviews.length;
        _followersCount = followers.length;
        _isLoadingRating = false;
      });
    } catch (e) {
      debugPrint('Error loading rating / followers: $e');
      if (!mounted) return;
      setState(() => _isLoadingRating = false);
    }
  }

  /// services are changed inside ServiceMenuEditor itself
  Future<void> _onServicesSaved() async {
    // adding / renaming a spa service sends the listing back to review
    try {
      final row = await supabase
          .from('salons')
          .select('review_status, review_note')
          .eq('id', widget.salonId)
          .single();
      if (!mounted) return;
      setState(() {
        _reviewStatus = row['review_status'] as String? ?? 'approved';
        _reviewNote = row['review_note'] as String?;
      });
    } catch (e) {
      debugPrint('⚠️ Could not refresh review status: $e');
    }
  }

  Widget _buildViewContent() {
    final isWeb = _isWeb;
    final isOpen = _isOpenNow();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildViewCover(isWeb),
        _buildViewLogoAndActions(isWeb),
        Container(
          margin: const EdgeInsets.only(top: 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildViewInfoSection(isOpen),
              const SizedBox(height: 20),
              _buildViewServiceMenuSection(),
              const SizedBox(height: 24),
              _buildViewAboutSection(),
              _buildViewDetailsSection(),
              const SizedBox(height: 24),
              _buildViewContactSection(),
              // loaded from the same row as the rest of the profile
              SocialLinksBar(links: _social.toColumns()),
              const SizedBox(height: 40),
            ],
          ),
        ),
      ],
    );
  }

  // ---------------- cover + logo ----------------

  Widget _buildViewCover(bool isWeb) {
    final topInset = MediaQuery.paddingOf(context).top;

    return Stack(
      children: [
        SizedBox(
          width: double.infinity,
          height: isWeb ? 350 : 280,
          child: _buildViewCoverImage(),
        ),
        Positioned(
          bottom: 0,
          left: 0,
          right: 0,
          height: 100,
          child: Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.transparent,
                  Colors.black.withValues(alpha: 0.3),
                  Colors.black.withValues(alpha: 0.6),
                ],
              ),
            ),
          ),
        ),
        // ✅ Mobile: back button inside the cover. On WEB the back button
        // is drawn at the far-left edge of the screen (see build()).
        if (!isWeb)
          Positioned(
            top: topInset + 12,
            left: 16,
            child: _buildViewCircleButton(
              icon: Icons.arrow_back,
              tooltip: 'Back',
              onTap: () => Navigator.pop(context),
            ),
          ),
        Positioned(
          top: topInset + 12,
          right: 16,
          child: Row(
            children: [
              _buildViewCircleButton(
                icon: Icons.edit,
                tooltip: 'Edit',
                onTap: _enterEditMode,
              ),
              const SizedBox(width: 8),
              _buildViewCircleButton(
                icon: Icons.delete_outline,
                tooltip: 'Delete Business',
                onTap: _isDeleting ? null : _deleteSalon,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildViewCircleButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.black.withValues(alpha: 0.35),
        shape: const CircleBorder(),
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Icon(icon, color: Colors.white, size: 22),
          ),
        ),
      ),
    );
  }

  Widget _buildViewCoverImage() {
    final url = _currentCoverUrl;
    if (url != null && url.isNotEmpty) {
      return Image.network(
        url,
        width: double.infinity,
        height: double.infinity,
        fit: BoxFit.cover,
        errorBuilder: (context, error, stackTrace) => _buildViewDefaultCover(),
      );
    }
    return _buildViewDefaultCover();
  }

  Widget _buildViewDefaultCover() {
    return Container(
      width: double.infinity,
      height: double.infinity,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: _isDark
              ? [
                  AppTheme.primary.withValues(alpha: 0.6),
                  AppTheme.primary.withValues(alpha: 0.7),
                  AppTheme.primary.withValues(alpha: 0.5),
                ]
              : [
                  AppTheme.primary.withValues(alpha: 0.8),
                  AppTheme.primary.withValues(alpha: 0.9),
                  AppTheme.primary,
                ],
        ),
      ),
      child: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.storefront,
              size: 60,
              color: Colors.white.withValues(alpha: 0.7),
            ),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Text(
                _nameController.text.trim().isEmpty
                    ? 'Business'
                    : _nameController.text.trim(),
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.bold,
                  color: Colors.white.withValues(alpha: 0.9),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildViewLogoAndActions(bool isWeb) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Transform.translate(
            offset: const Offset(0, -40),
            child: _buildViewLogo(isWeb),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  if (_hasMapLocation) ...[
                    OpenInMapsButton(
                      latitude: _latitude,
                      longitude: _longitude,
                      mapUrl: _mapUrlController.text,
                    ),
                    const SizedBox(width: 8),
                  ],
                  ElevatedButton.icon(
                    onPressed: _enterEditMode,
                    icon: const Icon(Icons.edit, size: 18),
                    label: const Text('Edit'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: context.primaryColor,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 10,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(30),
                      ),
                      elevation: 0,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildViewLogo(bool isWeb) {
    final logoSize = isWeb ? 120.0 : 90.0;
    final url = _currentLogoUrl;
    final hasLogo = url != null && url.isNotEmpty;
    final name = _nameController.text.trim();

    return Container(
      width: logoSize,
      height: logoSize,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: _isDark ? Colors.grey[800]! : Colors.white,
          width: isWeb ? 4 : 3,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.2),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
        image: hasLogo
            ? DecorationImage(image: NetworkImage(url), fit: BoxFit.cover)
            : null,
      ),
      child: !hasLogo
          ? Container(
              decoration: const BoxDecoration(
                color: AppTheme.primary,
                shape: BoxShape.circle,
              ),
              child: Center(
                child: Text(
                  name.isEmpty ? 'B' : name.substring(0, 1).toUpperCase(),
                  style: TextStyle(
                    fontSize: isWeb ? 48 : 36,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
              ),
            )
          : null,
    );
  }

  // ---------------- info card ----------------

  Widget _buildViewStarRating(double rating) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: List.generate(5, (index) {
        if (index < rating.floor()) {
          return const Icon(Icons.star, color: Colors.amber, size: 16);
        } else if (index < rating && rating - index > 0.5) {
          return const Icon(Icons.star_half, color: Colors.amber, size: 16);
        } else {
          return Icon(
            Icons.star_border,
            color: _isDark
                ? Colors.white30
                : Colors.amber.withValues(alpha: 0.7),
            size: 16,
          );
        }
      }),
    );
  }

  Widget _buildViewInfoSection(bool isOpen) {
    final locationLine = _composeFullAddress();
    final openText = _openTimeSalonLocal?.format(context) ?? '—';
    final closeText = _closeTimeSalonLocal?.format(context) ?? '—';
    // ✅ the hours on the USER's clock (reference only)
    final showUserTime =
        !_isSameTimezone && _openTimeUser != null && _closeTimeUser != null;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: context.cardColor,
          borderRadius: BorderRadius.circular(16),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.05),
              blurRadius: 10,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _nameController.text.trim().isEmpty
                  ? 'Unnamed Business'
                  : _nameController.text.trim(),
              style: context.headlineMedium.copyWith(color: context.textColor),
            ),
            ListingStatusBanner(status: _reviewStatus, note: _reviewNote),
            if (_selectedBusinessTypeNames != null) ...[
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 3,
                ),
                decoration: BoxDecoration(
                  color: AppTheme.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  _selectedBusinessTypeNames!,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.primary,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 6),
            if (!_isLoadingRating)
              Wrap(
                spacing: 16,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildViewStarRating(_averageRating),
                      const SizedBox(width: 6),
                      Text(
                        _averageRating.toStringAsFixed(1),
                        style: context.bodyMedium.copyWith(
                          fontWeight: FontWeight.w600,
                          color: context.textColor,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '($_totalReviews reviews)',
                        style: context.bodySmall.copyWith(
                          color: context.secondaryTextColor,
                        ),
                      ),
                    ],
                  ),
                  Container(
                    width: 4,
                    height: 4,
                    decoration: BoxDecoration(
                      color: _isDark ? Colors.white30 : Colors.grey[400],
                      shape: BoxShape.circle,
                    ),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.people,
                        size: 16,
                        color: context.secondaryTextColor,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '$_followersCount followers',
                        style: context.bodySmall.copyWith(
                          color: context.secondaryTextColor,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            if (locationLine.isNotEmpty) ...[
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Icon(
                      Icons.location_on,
                      size: 16,
                      color: context.secondaryTextColor,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      locationLine,
                      style: context.bodyMedium.copyWith(
                        color: context.secondaryTextColor,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 16,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.access_time,
                      size: 16,
                      color: context.secondaryTextColor,
                    ),
                    const SizedBox(width: 6),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '$openText - $closeText',
                          style: context.bodyMedium.copyWith(
                            color: context.secondaryTextColor,
                          ),
                        ),
                        if (showUserTime)
                          Text(
                            'Your time: ${_openTimeUser!.format(context)} - ${_closeTimeUser!.format(context)}',
                            style: context.bodySmall.copyWith(
                              color: _isDark
                                  ? Colors.blue[300]
                                  : Colors.blue[700],
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: isOpen
                        ? Colors.green.withValues(alpha: 0.1)
                        : Colors.red.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: isOpen ? Colors.green : Colors.red,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        isOpen ? 'Open Now' : 'Closed',
                        style: context.bodySmall.copyWith(
                          color: isOpen ? Colors.green : Colors.red,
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
    );
  }

  // ---------------- service menu (same as the owner dashboard) ----------------

  Widget _buildViewServiceMenuSection() {
    final isDark = _isDark;
    const accent = Colors.green;
    final paper = isDark ? const Color(0xFF17201A) : const Color(0xFFF6FBF6);

    final horizontalMargin = _isWeb ? 16.0 : 0.0;
    final horizontalPadding = _isWeb ? 20.0 : 10.0;
    final cornerRadius = _isWeb ? 20.0 : 0.0;

    return Container(
      margin: EdgeInsets.symmetric(horizontal: horizontalMargin),
      decoration: BoxDecoration(
        color: paper,
        borderRadius: BorderRadius.circular(cornerRadius),
        border: _isWeb
            ? Border.all(
                color: accent.withValues(alpha: isDark ? 0.35 : 0.25),
                width: 1.2,
              )
            : Border(
                top: BorderSide(
                  color: accent.withValues(alpha: isDark ? 0.3 : 0.2),
                ),
                bottom: BorderSide(
                  color: accent.withValues(alpha: isDark ? 0.3 : 0.2),
                ),
              ),
        boxShadow: _isWeb
            ? [
                BoxShadow(
                  color: accent.withValues(alpha: isDark ? 0.12 : 0.14),
                  blurRadius: 16.0,
                  offset: const Offset(0, 4),
                ),
              ]
            : null,
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          horizontalPadding,
          16,
          horizontalPadding,
          16,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: isDark ? 0.24 : 0.14),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.menu_book_rounded,
                    size: 20,
                    color: accent,
                  ),
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    'Service Menu',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 0.3,
                      color: isDark ? Colors.white : Colors.black87,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Categories contain services. Services contain variants.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 11.5,
                color: isDark ? Colors.white60 : Colors.grey[600],
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: Divider(
                    color: accent.withValues(alpha: 0.35),
                    height: 1,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Icon(
                    Icons.auto_awesome,
                    size: 13,
                    color: accent.withValues(alpha: 0.7),
                  ),
                ),
                Expanded(
                  child: Divider(
                    color: accent.withValues(alpha: 0.35),
                    height: 1,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            ServiceMenuEditor(
              key: ValueKey('service_menu_${widget.salonId}'),
              salonId: widget.salonId,
              showHeader: false,
              accentColor: accent,
              onSaved: _onServicesSaved,
            ),
          ],
        ),
      ),
    );
  }

  // ---------------- about / details / contact ----------------

  Widget _buildViewAboutSection() {
    final description = _descriptionController.text.trim();
    if (description.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'About',
            style: context.titleLarge.copyWith(color: context.textColor),
          ),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: context.cardColor,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: context.dividerColor),
            ),
            child: Text(
              description,
              style: context.bodyMedium.copyWith(
                color: context.secondaryTextColor,
                height: 1.5,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// the saved data that is not part of the profile design above
  Widget _buildViewDetailsSection() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: _buildViewInfoCard(
        title: 'Business Details',
        icon: Icons.store,
        rows: [
          _ViewRow(
            label: 'Business Type',
            value: _selectedBusinessTypeNames ?? '—',
          ),
          _ViewRow(label: 'Country', value: '$_countryFlag $_countryName'),
          _ViewRow(
            label: _levelLabel(1, 'Province / State'),
            value: _dash(_provinceController.text),
          ),
          _ViewRow(
            label: _levelLabel(2, 'District'),
            value: _dash(_districtController.text),
          ),
          _ViewRow(
            label: _levelLabel(3, 'City / Town'),
            value: _dash(_cityController.text),
          ),
          _ViewRow(
            label: 'Business Timezone',
            value: _getSalonTimezoneDisplay(),
          ),
          _ViewRow(
            label: 'Currency',
            value: '$_dbCurrencyCode ($_dbCurrencySymbol)',
          ),
        ],
      ),
    );
  }

  Widget _buildViewContactTile({
    required IconData icon,
    required String title,
    required String subtitle,
    VoidCallback? onTap,
  }) {
    return ListTile(
      leading: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: context.primaryColor.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(icon, color: context.primaryColor, size: 22),
      ),
      title: Text(
        title,
        style: context.bodyMedium.copyWith(
          fontWeight: FontWeight.w600,
          color: context.textColor,
        ),
      ),
      subtitle: Text(
        subtitle,
        style: context.bodySmall.copyWith(color: context.secondaryTextColor),
      ),
      trailing: onTap == null
          ? null
          : Icon(
              Icons.chevron_right,
              size: 20,
              color: context.secondaryTextColor,
            ),
      onTap: onTap,
    );
  }

  Widget _buildViewContactSection() {
    final tiles = <Widget>[];

    if (_dbPhone.isNotEmpty) {
      tiles.add(
        _buildViewContactTile(
          icon: Icons.phone,
          title: 'Phone',
          subtitle: _dbPhone,
        ),
      );
    }

    final email = _emailController.text.trim();
    if (email.isNotEmpty) {
      tiles.add(
        _buildViewContactTile(
          icon: Icons.email,
          title: 'Email',
          subtitle: email,
        ),
      );
    }

    final address = _addressController.text.trim();
    if (address.isNotEmpty) {
      tiles.add(
        _buildViewContactTile(
          icon: Icons.location_on,
          title: 'Address',
          subtitle: address,
        ),
      );
    }

    if (_hasMapLocation) {
      tiles.add(
        _buildViewContactTile(
          icon: Icons.pin_drop,
          title: 'Map Location',
          subtitle: _mapLocationSummary(),
          onTap: () async {
            final ok = await MapLinkUtils.openLocation(
              latitude: _latitude,
              longitude: _longitude,
              mapUrl: _mapUrlController.text,
            );
            if (!ok) _showSnackBar('Could not open the map', Colors.red);
          },
        ),
      );
    }

    if (tiles.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Contact & Location',
            style: context.titleLarge.copyWith(color: context.textColor),
          ),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            decoration: BoxDecoration(
              color: context.cardColor,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: context.dividerColor),
            ),
            child: Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(16),
              clipBehavior: Clip.antiAlias,
              child: Column(children: tiles),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildViewInfoCard({
    required String title,
    required IconData icon,
    required List<_ViewRow> rows,
  }) {
    final isDark = _isDark;

    return Card(
      color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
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
                    color: AppTheme.primary.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(icon, color: AppTheme.primary, size: 20),
                ),
                const SizedBox(width: 12),
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: isDark ? Colors.white : Colors.black87,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            ...rows.map(
              (r) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 120,
                      child: Text(
                        r.label,
                        style: TextStyle(
                          fontSize: 13,
                          color: isDark ? Colors.white60 : Colors.grey[600],
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        r.value,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: isDark ? Colors.white : Colors.black87,
                        ),
                      ),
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

  // ============================================
  // EDIT MODE — cover/logo (interactive)
  // ============================================

  Widget _buildCoverSection() {
    final isDesktop = _isWeb;
    final isDark = _isDark;

    final hasImage =
        _coverFile != null ||
        _coverWebBytes != null ||
        _currentCoverUrl != null;

    return Container(
      height: isDesktop ? 250 : 180,
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 24),
      child: Stack(
        children: [
          GestureDetector(
            onTap: _showCoverSourceDialog,
            child: Container(
              width: double.infinity,
              height: double.infinity,
              decoration: BoxDecoration(
                color: isDark ? Colors.grey[800] : Colors.grey[200],
                borderRadius: BorderRadius.circular(16),
                image: hasImage
                    ? DecorationImage(
                        image: _getCoverImageProvider(),
                        fit: BoxFit.cover,
                      )
                    : null,
              ),
              child: !hasImage
                  ? Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.add_photo_alternate,
                            size: isDesktop ? 48 : 36,
                            color: isDark ? Colors.white30 : Colors.grey[400],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Tap to add cover photo',
                            style: TextStyle(
                              color: isDark ? Colors.white60 : Colors.grey[600],
                            ),
                          ),
                        ],
                      ),
                    )
                  : null,
            ),
          ),
          if (hasImage)
            Positioned(
              bottom: 12,
              right: 12,
              child: GestureDetector(
                onTap: _showCoverSourceDialog,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.edit, size: 14, color: Colors.white),
                      SizedBox(width: 4),
                      Text(
                        'Edit',
                        style: TextStyle(color: Colors.white, fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  ImageProvider _getCoverImageProvider() {
    if (_coverWebBytes != null) return MemoryImage(_coverWebBytes!);
    if (_coverFile != null) return FileImage(_coverFile!);
    if (_currentCoverUrl != null) return NetworkImage(_currentCoverUrl!);
    // This should never be reached — hasImage check guards it
    return const AssetImage('assets/placeholder.png');
  }

  Widget _buildLogoSeparate() {
    final isDesktop = _isWeb;
    final isDark = _isDark;

    final hasImage =
        _logoFile != null || _logoWebBytes != null || _currentLogoUrl != null;

    return Container(
      margin: const EdgeInsets.only(left: 16, top: 0, bottom: 16),
      child: GestureDetector(
        onTap: _showLogoSourceDialog,
        child: Container(
          width: isDesktop ? 100 : 80,
          height: isDesktop ? 100 : 80,
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF2A2A2A) : Colors.white,
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.2),
                blurRadius: 8,
                offset: const Offset(0, 2),
              ),
            ],
            image: hasImage
                ? DecorationImage(
                    image: _getLogoImageProvider(),
                    fit: BoxFit.cover,
                  )
                : null,
          ),
          child: !hasImage
              ? Container(
                  decoration: BoxDecoration(
                    color: isDark ? Colors.grey[800] : Colors.grey[300],
                    shape: BoxShape.circle,
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.add_a_photo,
                        size: isDesktop ? 30 : 24,
                        color: isDark ? Colors.white70 : Colors.grey[600],
                      ),
                      SizedBox(height: isDesktop ? 4 : 2),
                      Text(
                        'Add Logo',
                        style: TextStyle(
                          fontSize: isDesktop ? 10 : 8,
                          color: isDark ? Colors.white70 : Colors.grey[600],
                        ),
                      ),
                    ],
                  ),
                )
              : Stack(
                  children: [
                    const CircleAvatar(
                      backgroundColor: Colors.transparent,
                      radius: 50,
                    ),
                    Positioned(
                      bottom: 0,
                      right: 0,
                      child: Container(
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          color: AppTheme.primary,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 2),
                        ),
                        child: const Icon(
                          Icons.edit,
                          size: 14,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  ImageProvider _getLogoImageProvider() {
    if (_logoWebBytes != null) return MemoryImage(_logoWebBytes!);
    if (_logoFile != null) return FileImage(_logoFile!);
    if (_currentLogoUrl != null) return NetworkImage(_currentLogoUrl!);
    // This should never be reached — hasImage check guards it
    return const AssetImage('assets/placeholder.png');
  }

  void _showLogoSourceDialog() {
    final isDark = _isDark;

    showModalBottomSheet(
      context: context,
      backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'Add Logo',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: isDark ? Colors.white : Colors.black87,
                ),
              ),
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.photo_library, color: AppTheme.primary),
              title: Text(
                'Choose from Gallery',
                style: TextStyle(color: isDark ? Colors.white : Colors.black87),
              ),
              onTap: () {
                Navigator.pop(sheetContext);
                _pickLogo();
              },
            ),
            ListTile(
              leading: const Icon(Icons.camera_alt, color: AppTheme.primary),
              title: Text(
                'Take a Photo',
                style: TextStyle(color: isDark ? Colors.white : Colors.black87),
              ),
              onTap: () {
                Navigator.pop(sheetContext);
                _takeLogoPhoto();
              },
            ),
            if (_logoFile != null ||
                _logoWebBytes != null ||
                _currentLogoUrl != null)
              ListTile(
                leading: const Icon(Icons.delete, color: Colors.red),
                title: Text(
                  'Remove Logo',
                  style: TextStyle(
                    color: isDark ? Colors.red[300] : Colors.red,
                  ),
                ),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _removeLogo();
                },
              ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  void _showCoverSourceDialog() {
    final isDark = _isDark;

    showModalBottomSheet(
      context: context,
      backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'Add Cover Photo',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: isDark ? Colors.white : Colors.black87,
                ),
              ),
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.photo_library, color: AppTheme.primary),
              title: Text(
                'Choose from Gallery',
                style: TextStyle(color: isDark ? Colors.white : Colors.black87),
              ),
              onTap: () {
                Navigator.pop(sheetContext);
                _pickCover();
              },
            ),
            ListTile(
              leading: const Icon(Icons.camera_alt, color: AppTheme.primary),
              title: Text(
                'Take a Photo',
                style: TextStyle(color: isDark ? Colors.white : Colors.black87),
              ),
              onTap: () {
                Navigator.pop(sheetContext);
                _takeCoverPhoto();
              },
            ),
            if (_coverFile != null ||
                _coverWebBytes != null ||
                _currentCoverUrl != null)
              ListTile(
                leading: const Icon(Icons.delete, color: Colors.red),
                title: Text(
                  'Remove Cover',
                  style: TextStyle(
                    color: isDark ? Colors.red[300] : Colors.red,
                  ),
                ),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _removeCover();
                },
              ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  // ============================================================
  // ✅ PHONE FIELD (country code picker + number)
  // ============================================================
  Widget _buildPhoneField() {
    final isDark = _isDark;
    final hasText = _phoneController.text.trim().isNotEmpty;
    final showError = hasText && !_isPhoneValid;
    final e164 = _buildE164();

    final errorMessage = _phoneIso == 'LK'
        ? 'Enter valid phone number (e.g., 0771234567)'
        : 'Enter a valid phone number';

    final borderColor = isDark ? Colors.grey[700]! : Colors.grey[300]!;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ---------- Country code button ----------
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: _showDialCodePicker,
                child: Container(
                  height: 48,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: isDark ? const Color(0xFF2A2A2A) : Colors.white,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: borderColor),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _currentDialFlag,
                        style: const TextStyle(fontSize: 20),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _currentDial,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: isDark ? Colors.white : Colors.black87,
                        ),
                      ),
                      Icon(
                        Icons.arrow_drop_down,
                        color: isDark ? Colors.white70 : Colors.grey[600],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              // ---------- Number ----------
              Expanded(
                child: TextFormField(
                  controller: _phoneController,
                  style: TextStyle(
                    color: isDark ? Colors.white : Colors.black87,
                  ),
                  keyboardType: TextInputType.phone,
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9+\-\s()]')),
                    LengthLimitingTextInputFormatter(20),
                  ],
                  onChanged: _handlePhoneChanged,
                  decoration: InputDecoration(
                    labelText: 'Phone Number',
                    hintText: _phoneIso == 'LK' ? '0771234567' : 'Phone number',
                    hintStyle: TextStyle(
                      color: isDark ? Colors.white70 : Colors.grey,
                    ),
                    prefixIcon: Icon(
                      Icons.phone,
                      color: isDark ? Colors.white70 : Colors.grey,
                    ),
                    errorText: showError ? errorMessage : null,
                    errorMaxLines: 2,
                    errorStyle: TextStyle(
                      color: isDark ? Colors.red[300] : Colors.red,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: borderColor),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: borderColor),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: const BorderSide(
                        color: AppTheme.primary,
                        width: 2,
                      ),
                    ),
                    errorBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: const BorderSide(color: Colors.red, width: 1),
                    ),
                    focusedErrorBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: const BorderSide(color: Colors.red, width: 2),
                    ),
                    fillColor: isDark ? const Color(0xFF2A2A2A) : Colors.white,
                    filled: true,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Icon(
                Icons.auto_awesome,
                size: 11,
                color: isDark ? Colors.teal[300] : Colors.teal[700],
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  (e164 != null && _isPhoneValid)
                      ? 'Will be saved as $e164 (works with WhatsApp / SMS / calls)'
                      : 'Country code auto-detected from business timezone — tap to change',
                  style: TextStyle(
                    fontSize: 11,
                    color: isDark ? Colors.teal[300] : Colors.teal[700],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ============================================================
  // ✅ ADDRESS HELPERS (structured address)
  // ============================================================

  /// "colombo 03" → "Colombo 03"  (so filters group the same city together)
  String _titleCase(String input) {
    final cleaned = input.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (cleaned.isEmpty) return '';
    return cleaned
        .split(' ')
        .map(
          (w) =>
              w.isEmpty ? w : w[0].toUpperCase() + w.substring(1).toLowerCase(),
        )
        .join(' ');
  }

  /// Location summary for the review step (display only, NOT saved).
  /// The `address` column keeps exactly what the user typed.
  String _composeFullAddress() {
    final parts = [
      _addressController.text.trim(),
      _titleCase(_cityController.text),
      _titleCase(_districtController.text),
      _titleCase(_provinceController.text),
      _countryName,
    ].where((p) => p.isNotEmpty);
    return parts.join(', ');
  }

  String? _nullIfEmpty(String value) =>
      value.trim().isEmpty ? null : value.trim();

  /// Country selector (looks like a text field, opens the country picker)
  Widget _buildCountryField() {
    final isDark = _isDark;
    final borderColor = isDark ? Colors.grey[700]! : Colors.grey[300]!;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: _showAddressCountryPicker,
            child: InputDecorator(
              decoration: InputDecoration(
                labelText: 'Country *',
                prefixIcon: Icon(
                  Icons.public,
                  color: isDark ? Colors.white70 : Colors.grey,
                ),
                suffixIcon: Icon(
                  Icons.arrow_drop_down,
                  color: isDark ? Colors.white70 : Colors.grey[600],
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: borderColor),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: borderColor),
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                fillColor: isDark ? const Color(0xFF2A2A2A) : Colors.white,
                filled: true,
              ),
              child: Row(
                children: [
                  Text(_countryFlag, style: const TextStyle(fontSize: 20)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _countryName,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        color: isDark ? Colors.white : Colors.black87,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Icon(
                Icons.auto_awesome,
                size: 11,
                color: isDark ? Colors.teal[300] : Colors.teal[700],
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  // ✅ the business timezone is fixed when the business is created
                  'Business timezone stays ${_getSalonTimezoneDisplay()} when you change the country',
                  style: TextStyle(
                    fontSize: 11,
                    color: isDark ? Colors.teal[300] : Colors.teal[700],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ============================================================
  // ✅ BUSINESS TYPE (loaded from the business_types table)
  // ============================================================
  Future<void> _loadBusinessTypes() async {
    if (mounted) {
      setState(() {
        _isLoadingBusinessTypes = true;
        _businessTypesLoadFailed = false;
      });
    }

    try {
      final data = await supabase
          .from('business_categories')
          .select(
            'id, display_name, icon_name, business_types('
            'id, display_name, icon_name, requires_review, review_kind, '
            'display_order, is_active)',
          )
          .eq('is_active', true)
          .order('display_order', ascending: true);

      final categories = <Map<String, dynamic>>[];
      final allTypes = <Map<String, dynamic>>[];
      for (final row in List<Map<String, dynamic>>.from(data as List)) {
        final types =
            List<Map<String, dynamic>>.from(row['business_types'] as List)
                .where((t) => t['is_active'] == true)
                .toList()
              ..sort(
                (a, b) => (a['display_order'] as int).compareTo(
                  b['display_order'] as int,
                ),
              );
        if (types.isEmpty) continue;
        categories.add({...row, 'business_types': types});
        allTypes.addAll(types);
      }

      if (!mounted) return;
      setState(() {
        _businessCategories = categories;
        _businessTypes = allTypes;
        _isLoadingBusinessTypes = false;
      });
    } catch (e) {
      debugPrint('❌ Error loading business types: $e');
      if (!mounted) return;
      setState(() {
        _businessCategories = [];
        _businessTypes = [];
        _isLoadingBusinessTypes = false;
        _businessTypesLoadFailed = true;
      });
    }
  }

  /// business_types.icon_name (text in DB) → Flutter icon
  IconData _businessTypeIcon(String? name) {
    switch (name) {
      case 'healing':
        return Icons.healing;
      case 'location_city':
        return Icons.location_city;
      case 'medical_services':
        return Icons.medical_services;
      case 'music_note':
        return Icons.music_note;
      case 'restaurant':
        return Icons.restaurant;
      case 'support_agent':
        return Icons.support_agent;
      case 'storefront':
        return Icons.storefront;
      case 'content_cut':
        return Icons.content_cut;
      case 'face_retouching_natural':
        return Icons.face_retouching_natural;
      case 'face':
        return Icons.face;
      case 'people':
        return Icons.people;
      case 'spa':
        return Icons.spa;
      case 'back_hand':
        return Icons.back_hand;
      case 'auto_awesome':
        return Icons.auto_awesome;
      case 'camera_alt':
        return Icons.camera_alt;
      case 'brush':
        return Icons.brush;
      case 'fitness_center':
        return Icons.fitness_center;
      case 'local_hospital':
        return Icons.local_hospital;
      case 'local_car_wash':
        return Icons.local_car_wash;
      case 'home_repair_service':
        return Icons.home_repair_service;
      case 'checkroom':
        return Icons.checkroom;
      case 'pets':
        return Icons.pets;
      case 'school':
        return Icons.school;
      case 'celebration':
        return Icons.celebration;
      case 'visibility':
        return Icons.visibility;
      case 'eco':
        return Icons.eco;
      case 'mic':
        return Icons.mic;
      case 'car_repair':
        return Icons.car_repair;
      case 'directions_car':
        return Icons.directions_car;
      default:
        return Icons.storefront;
    }
  }

  /// One business category: tap the name to open its business types.
  Widget _buildCategoryTile(Map<String, dynamic> category) {
    final isDark = _isDark;
    final categoryId = category['id'] as int;
    final types = category['business_types'] as List<Map<String, dynamic>>;
    final expanded = _expandedCategoryIds.contains(categoryId);
    final count = types
        .where((t) => _selectedTypeIds.contains(t['id']))
        .length;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF2A2A2A) : Colors.grey[50],
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: count > 0
              ? AppTheme.primary
              : (isDark ? Colors.grey[700]! : Colors.grey[300]!),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => setState(() {
              if (!_expandedCategoryIds.remove(categoryId)) {
                _expandedCategoryIds.add(categoryId);
              }
            }),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Icon(
                    _businessTypeIcon(category['icon_name'] as String?),
                    size: 20,
                    color: AppTheme.primary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      category['display_name'] as String,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: isDark ? Colors.white : Colors.black87,
                      ),
                    ),
                  ),
                  if (count > 0)
                    Text(
                      '$count selected',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.primary,
                      ),
                    ),
                  Icon(
                    expanded ? Icons.expand_less : Icons.expand_more,
                    color: isDark ? Colors.white70 : Colors.grey[700],
                  ),
                ],
              ),
            ),
          ),
          if (expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: types.map(_buildTypeChip).toList(),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildTypeChip(Map<String, dynamic> t) {
    final isDark = _isDark;
    final id = t['id'] as int;
    final selected = _selectedTypeIds.contains(id);

    return FilterChip(
      avatar: Icon(
        _businessTypeIcon(t['icon_name'] as String?),
        size: 18,
        color: selected ? Colors.white : AppTheme.primary,
      ),
      label: Text(t['display_name'] as String),
      selected: selected,
      showCheckmark: false,
      selectedColor: AppTheme.primary,
      backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      labelStyle: TextStyle(
        fontSize: 13,
        fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
        color: selected
            ? Colors.white
            : (isDark ? Colors.white : Colors.black87),
      ),
      onSelected: (value) => setState(() {
        if (value) {
          _selectedTypeIds.add(id);
        } else {
          _selectedTypeIds.remove(id);
        }
      }),
    );
  }

  Widget _buildBusinessTypeSelector() {
    final isDark = _isDark;

    Widget content;
    if (_isLoadingBusinessTypes) {
      content = const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    } else if (_businessTypesLoadFailed) {
      content = Row(
        children: [
          Expanded(
            child: Text(
              'Could not load business types',
              style: TextStyle(
                fontSize: 12,
                color: isDark ? Colors.red[300] : Colors.red,
              ),
            ),
          ),
          TextButton.icon(
            onPressed: _loadBusinessTypes,
            icon: const Icon(Icons.refresh, size: 16),
            label: const Text('Retry'),
          ),
        ],
      );
    } else if (_businessTypes.isEmpty) {
      content = Text(
        'No business types available',
        style: TextStyle(
          fontSize: 12,
          color: isDark ? Colors.white60 : Colors.grey[600],
        ),
      );
    } else {
      content = Column(
        children: [
          for (final c in _businessCategories) _buildCategoryTile(c),
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Business Type * (you can select more than one)',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: isDark ? Colors.white70 : Colors.grey[700],
            ),
          ),
          const SizedBox(height: 8),
          content,
        ],
      ),
    );
  }

  // ============================================================
  // ✅ LOCATION HIERARCHY  (country → province → district → city)
  //
  // Data comes from the `locations` + `country_location_levels` tables.
  //  - Level names come from the DB (LK: Province / District / City / Town).
  //  - A country with no data (or a level with no rows) falls back to normal
  //    text fields, so owners from ANY country can still register.
  //  - The selected NAMES are stored in the text controllers, so saving,
  //    view mode and the review step work exactly the same as before.
  // ============================================================
  Map<int, String> _levelLabels = {}; // level → label for the selected country
  List<Map<String, dynamic>> _provinceOptions = [];
  List<Map<String, dynamic>> _districtOptions = [];
  List<Map<String, dynamic>> _cityOptions = [];
  int? _provinceId;
  int? _districtId;
  bool _cityManual = false; // "Other (type manually)" chosen for the city
  bool _isLoadingLocations = false;

  String _levelLabel(int level, String fallback) =>
      _levelLabels[level] ?? fallback;

  /// Is this level asked for the selected country?
  bool _levelVisible(int level) {
    if (level == 3) return true; // city is always asked
    if (_levelLabels.isEmpty) return true; // unknown country → free text
    return _levelLabels.containsKey(level);
  }

  /// 'hidden' | 'text' | 'dropdown' | 'disabled'
  String _provinceMode() {
    if (!_levelVisible(1)) return 'hidden';
    return _provinceOptions.isNotEmpty ? 'dropdown' : 'text';
  }

  String _districtMode() {
    if (!_levelVisible(2)) return 'hidden';
    if (_provinceMode() != 'dropdown') return 'text';
    if (_provinceId == null) return 'disabled';
    return _districtOptions.isNotEmpty ? 'dropdown' : 'text';
  }

  String _cityMode() {
    final parentMode = _levelVisible(2) ? _districtMode() : _provinceMode();
    if (parentMode == 'disabled') return 'disabled';
    if (parentMode != 'dropdown') return 'text';
    if (_cityParentId == null) return 'disabled';
    if (_cityOptions.isEmpty || _cityManual) return 'text';
    return 'dropdown';
  }

  /// the row the cities hang under (district, or province if the country
  /// has no district level)
  int? get _cityParentId => _levelVisible(2) ? _districtId : _provinceId;

  int? _findIdByName(List<Map<String, dynamic>> list, String name) {
    final n = name.trim().toLowerCase();
    if (n.isEmpty) return null;
    for (final o in list) {
      if ((o['name'] as String).trim().toLowerCase() == n) {
        return o['id'] as int;
      }
    }
    return null;
  }

  Future<List<Map<String, dynamic>>> _fetchLocations({
    required String iso,
    required int level,
    int? parentId,
  }) async {
    var q = supabase
        .from('locations')
        .select('id, name')
        .eq('country_code', iso)
        .eq('level', level)
        .eq('is_active', true);
    if (parentId != null) q = q.eq('parent_id', parentId);
    final data = await q.order('name', ascending: true);
    return List<Map<String, dynamic>>.from(data as List);
  }

  /// Load the level names + provinces of the selected country.
  /// restoreFromText = true (Edit screen): re-select the saved province /
  /// district / city in the dropdowns by matching the saved names.
  Future<void> _loadLocationConfig({bool restoreFromText = false}) async {
    final iso = _countryIso;
    if (mounted) setState(() => _isLoadingLocations = true);

    try {
      final lv = await supabase
          .from('country_location_levels')
          .select('level, label')
          .eq('country_code', iso);

      final labels = <int, String>{};
      for (final r in List<Map<String, dynamic>>.from(lv as List)) {
        labels[r['level'] as int] = r['label'] as String;
      }

      List<Map<String, dynamic>> provs = [];
      if (labels.containsKey(1)) {
        provs = await _fetchLocations(iso: iso, level: 1);
      }

      int? provId;
      int? distId;
      List<Map<String, dynamic>> dists = [];
      List<Map<String, dynamic>> cities = [];
      var manual = false;

      if (restoreFromText && provs.isNotEmpty) {
        provId = _findIdByName(provs, _provinceController.text);
        if (provId != null) {
          final hasDistrictLevel = labels.containsKey(2);
          if (hasDistrictLevel) {
            dists = await _fetchLocations(iso: iso, level: 2, parentId: provId);
            distId = _findIdByName(dists, _districtController.text);
          }
          final cityParent = hasDistrictLevel ? distId : provId;
          if (cityParent != null) {
            cities = await _fetchLocations(
              iso: iso,
              level: 3,
              parentId: cityParent,
            );
            final typed = _cityController.text.trim();
            manual = typed.isNotEmpty && _findIdByName(cities, typed) == null;
          }
        }
      }

      // the country was changed while loading → ignore this result
      if (!mounted || iso != _countryIso) return;
      setState(() {
        _levelLabels = labels;
        _provinceOptions = provs;
        _provinceId = provId;
        _districtOptions = dists;
        _districtId = distId;
        _cityOptions = cities;
        _cityManual = manual;
        _isLoadingLocations = false;
      });
    } catch (e) {
      debugPrint('❌ Error loading locations: $e');
      if (!mounted || iso != _countryIso) return;
      // no data / no network → plain text fields
      setState(() {
        _levelLabels = {};
        _provinceOptions = [];
        _districtOptions = [];
        _cityOptions = [];
        _provinceId = null;
        _districtId = null;
        _cityManual = false;
        _isLoadingLocations = false;
      });
    }
  }

  /// Country changed: the old province / district / city are meaningless
  void _onCountryChanged() {
    setState(() {
      _provinceController.clear();
      _districtController.clear();
      _cityController.clear();
      _provinceId = null;
      _districtId = null;
      _provinceOptions = [];
      _districtOptions = [];
      _cityOptions = [];
      _cityManual = false;
      _levelLabels = {};
    });
    _loadLocationConfig();
  }

  Future<void> _selectProvince(Map<String, dynamic> p) async {
    final id = p['id'] as int;
    setState(() {
      _provinceId = id;
      _provinceController.text = p['name'] as String;
      _districtId = null;
      _districtController.clear();
      _districtOptions = [];
      _cityOptions = [];
      _cityController.clear();
      _cityManual = false;
    });

    final iso = _countryIso;
    try {
      if (_levelVisible(2)) {
        final d = await _fetchLocations(iso: iso, level: 2, parentId: id);
        if (!mounted || _provinceId != id) return;
        setState(() => _districtOptions = d);
      } else {
        final c = await _fetchLocations(iso: iso, level: 3, parentId: id);
        if (!mounted || _provinceId != id) return;
        setState(() => _cityOptions = c);
      }
    } catch (e) {
      debugPrint('❌ Error loading districts: $e');
    }
  }

  Future<void> _selectDistrict(Map<String, dynamic> d) async {
    final id = d['id'] as int;
    setState(() {
      _districtId = id;
      _districtController.text = d['name'] as String;
      _cityOptions = [];
      _cityController.clear();
      _cityManual = false;
    });

    try {
      final c = await _fetchLocations(iso: _countryIso, level: 3, parentId: id);
      if (!mounted || _districtId != id) return;
      setState(() => _cityOptions = c);
    } catch (e) {
      debugPrint('❌ Error loading cities: $e');
    }
  }

  void _selectCity(Map<String, dynamic> c) {
    setState(() {
      _cityController.text = c['name'] as String;
      _cityManual = false;
    });
  }

  /// Searchable list (bottom sheet) for province / district / city
  void _showLocationPicker({
    required String title,
    required List<Map<String, dynamic>> options,
    required String currentName,
    required void Function(Map<String, dynamic> option) onSelected,
    VoidCallback? onOther,
  }) {
    final isDark = _isDark;
    String query = '';

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final q = query.trim().toLowerCase();
          final list = options
              .where(
                (o) =>
                    q.isEmpty ||
                    (o['name'] as String).toLowerCase().contains(q),
              )
              .toList();
          final showOther = onOther != null && q.isEmpty;

          return SafeArea(
            child: Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.of(ctx).viewInsets.bottom,
              ),
              child: SizedBox(
                height: MediaQuery.of(ctx).size.height * 0.7,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        title,
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          color: isDark ? Colors.white : Colors.black87,
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: TextField(
                        style: TextStyle(
                          color: isDark ? Colors.white : Colors.black87,
                        ),
                        onChanged: (v) => setSheetState(() => query = v),
                        decoration: InputDecoration(
                          hintText: 'Search',
                          hintStyle: TextStyle(
                            color: isDark ? Colors.white70 : Colors.grey,
                          ),
                          prefixIcon: Icon(
                            Icons.search,
                            color: isDark ? Colors.white70 : Colors.grey,
                          ),
                          filled: true,
                          fillColor: isDark
                              ? const Color(0xFF2A2A2A)
                              : Colors.grey[100],
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: ListView.builder(
                        itemCount: list.length + (showOther ? 1 : 0),
                        itemBuilder: (_, i) {
                          if (i == list.length) {
                            return ListTile(
                              leading: const Icon(
                                Icons.edit_location_alt,
                                color: AppTheme.primary,
                              ),
                              title: const Text(
                                'Other (type manually)',
                                style: TextStyle(
                                  color: AppTheme.primary,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              onTap: () {
                                Navigator.pop(sheetContext);
                                onOther?.call();
                              },
                            );
                          }
                          final o = list[i];
                          final name = o['name'] as String;
                          final selected = name == currentName;
                          return ListTile(
                            title: Text(
                              name,
                              style: TextStyle(
                                color: isDark ? Colors.white : Colors.black87,
                                fontWeight: selected
                                    ? FontWeight.w700
                                    : FontWeight.normal,
                              ),
                            ),
                            trailing: selected
                                ? const Icon(
                                    Icons.check_circle,
                                    color: AppTheme.primary,
                                    size: 20,
                                  )
                                : null,
                            onTap: () {
                              Navigator.pop(sheetContext);
                              onSelected(o);
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// A field that looks like a text field but opens a picker
  Widget _buildPickerField({
    required String label,
    required IconData icon,
    required String value,
    required String hint,
    required VoidCallback? onTap,
  }) {
    final isDark = _isDark;
    final borderColor = isDark ? Colors.grey[700]! : Colors.grey[300]!;
    final enabled = onTap != null;
    final hasValue = value.trim().isNotEmpty;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: InputDecorator(
          decoration: InputDecoration(
            labelText: label,
            prefixIcon: Icon(
              icon,
              color: isDark ? Colors.white70 : Colors.grey,
            ),
            suffixIcon: Icon(
              Icons.arrow_drop_down,
              color: enabled
                  ? (isDark ? Colors.white70 : Colors.grey[600])
                  : Colors.grey[400],
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide(color: borderColor),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide(color: borderColor),
            ),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 10,
            ),
            fillColor: isDark ? const Color(0xFF2A2A2A) : Colors.white,
            filled: true,
          ),
          child: Text(
            hasValue ? value : hint,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 15,
              color: hasValue
                  ? (isDark ? Colors.white : Colors.black87)
                  : (isDark ? Colors.white38 : Colors.grey[500]),
            ),
          ),
        ),
      ),
    );
  }

  /// Province → District → City (dropdowns, or text fields when there is
  /// no data for the selected country)
  Widget _buildLocationFields() {
    final isDark = _isDark;
    final pMode = _provinceMode();
    final dMode = _districtMode();
    final cMode = _cityMode();

    final pLabel = _levelLabel(1, 'Province / State');
    final dLabel = _levelLabel(2, 'District');
    final cLabel = _levelLabel(3, 'City / Town');

    final children = <Widget>[];

    if (_isLoadingLocations) {
      children.add(
        const Padding(
          padding: EdgeInsets.only(bottom: 8),
          child: LinearProgressIndicator(minHeight: 2),
        ),
      );
    }

    // ---------- Province ----------
    if (pMode == 'dropdown') {
      children.add(
        _buildPickerField(
          label: pLabel,
          icon: Icons.map,
          value: _provinceController.text,
          hint: 'Select ${pLabel.toLowerCase()}',
          onTap: () => _showLocationPicker(
            title: 'Select $pLabel',
            options: _provinceOptions,
            currentName: _provinceController.text,
            onSelected: _selectProvince,
          ),
        ),
      );
      children.add(const SizedBox(height: 12));
    } else if (pMode == 'text') {
      children.add(
        _buildTextField(
          controller: _provinceController,
          label: pLabel,
          hint: 'Enter ${pLabel.toLowerCase()}',
          icon: Icons.map,
        ),
      );
      children.add(const SizedBox(height: 12));
    }

    // ---------- District ----------
    if (dMode == 'dropdown' || dMode == 'disabled') {
      children.add(
        _buildPickerField(
          label: dLabel,
          icon: Icons.account_tree,
          value: _districtController.text,
          hint: dMode == 'disabled'
              ? 'Select ${pLabel.toLowerCase()} first'
              : 'Select ${dLabel.toLowerCase()}',
          onTap: dMode == 'dropdown'
              ? () => _showLocationPicker(
                  title: 'Select $dLabel',
                  options: _districtOptions,
                  currentName: _districtController.text,
                  onSelected: _selectDistrict,
                )
              : null,
        ),
      );
      children.add(const SizedBox(height: 12));
    } else if (dMode == 'text') {
      children.add(
        _buildTextField(
          controller: _districtController,
          label: dLabel,
          hint: 'Enter ${dLabel.toLowerCase()}',
          icon: Icons.account_tree,
        ),
      );
      children.add(const SizedBox(height: 12));
    }

    // ---------- City (required) ----------
    if (cMode == 'dropdown' || cMode == 'disabled') {
      final upperLabel = _levelVisible(2) ? dLabel : pLabel;
      children.add(
        _buildPickerField(
          label: '$cLabel *',
          icon: Icons.location_city,
          value: _cityController.text,
          hint: cMode == 'disabled'
              ? 'Select ${upperLabel.toLowerCase()} first'
              : 'Select ${cLabel.toLowerCase()}',
          onTap: cMode == 'dropdown'
              ? () => _showLocationPicker(
                  title: 'Select $cLabel',
                  options: _cityOptions,
                  currentName: _cityController.text,
                  onSelected: _selectCity,
                  onOther: () => setState(() {
                    _cityManual = true;
                    _cityController.clear();
                  }),
                )
              : null,
        ),
      );
    } else {
      children.add(
        _buildTextField(
          controller: _cityController,
          label: '$cLabel *',
          hint: 'Enter ${cLabel.toLowerCase()}',
          icon: Icons.location_city,
          rebuildOnChange: true,
        ),
      );
      if (_cityManual && _cityOptions.isNotEmpty) {
        children.add(
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() {
                _cityManual = false;
                _cityController.clear();
              }),
              icon: const Icon(Icons.list, size: 16),
              label: const Text('Choose from list'),
              style: TextButton.styleFrom(
                foregroundColor: isDark ? Colors.teal[300] : Colors.teal[700],
              ),
            ),
          ),
        );
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }

  // ============================================================
  // ✅ MAP LOCATION  (current location OR a pasted map link)
  //
  //  - Source of truth = latitude / longitude (+ optional map_url).
  //  - ONE source at a time: using GPS clears the link, pasting a link
  //    replaces the coordinates (taken from the link when it has them).
  //  - The link is checked with MapLinkUtils (allow-list, https only,
  //    no look-alike hosts ...). The database trigger repeats the same
  //    check, so nobody can skip it by calling the API directly.
  // ============================================================
  final TextEditingController _mapUrlController = TextEditingController();
  double? _latitude;
  double? _longitude;
  bool _isGettingLocation = false;
  String? _mapUrlError;

  bool get _hasMapLocation =>
      MapLinkUtils.hasValidCoordinates(_latitude, _longitude) ||
      (_mapUrlError == null &&
          MapLinkUtils.check(_mapUrlController.text).uri != null);

  /// normalised link for the DB (null when empty / invalid)
  String? _mapUrlForSave() {
    final c = MapLinkUtils.check(_mapUrlController.text);
    return (c.ok && c.uri != null) ? c.uri.toString() : null;
  }

  /// coordinates only when both are valid
  double? get _latitudeForSave =>
      MapLinkUtils.hasValidCoordinates(_latitude, _longitude)
      ? _latitude
      : null;

  double? get _longitudeForSave =>
      MapLinkUtils.hasValidCoordinates(_latitude, _longitude)
      ? _longitude
      : null;

  String _mapLocationSummary() {
    if (MapLinkUtils.hasValidCoordinates(_latitude, _longitude)) {
      return '${MapLinkUtils.formatCoordinate(_latitude!)}, '
          '${MapLinkUtils.formatCoordinate(_longitude!)}';
    }
    final c = MapLinkUtils.check(_mapUrlController.text);
    if (c.ok && c.uri != null) return 'Map link added (${c.uri!.host})';
    return 'Not set';
  }

  void _onMapUrlChanged(String value) {
    final c = MapLinkUtils.check(value);
    setState(() {
      if (value.trim().isEmpty) {
        _mapUrlError = null;
        _latitude = null;
        _longitude = null;
      } else if (!c.ok) {
        _mapUrlError = c.error;
        _latitude = null;
        _longitude = null;
      } else {
        _mapUrlError = null;
        // coordinates found inside the link (short links have none)
        _latitude = c.latitude;
        _longitude = c.longitude;
      }
    });
  }

  void _clearMapLocation() {
    setState(() {
      _mapUrlController.clear();
      _mapUrlError = null;
      _latitude = null;
      _longitude = null;
    });
  }

  Future<void> _useCurrentLocation() async {
    if (_isGettingLocation) return;

    // Explain first: the owner must be AT the business
    final proceed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Use current location?'),
        content: const Text(
          'Your phone\'s current position will be saved as the location of '
          'this business. Do this only while you are at the business.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Use my location'),
          ),
        ],
      ),
    );
    if (proceed != true || !mounted) return;

    setState(() => _isGettingLocation = true);
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) {
        _showSnackBar('Turn on location services and try again', Colors.orange);
        return;
      }

      // permission is asked only now (when the button is tapped)
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        _showSnackBar(
          'Location permission is needed. You can also paste a map link.',
          Colors.orange,
        );
        return;
      }

      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 20),
        ),
      );

      if (!MapLinkUtils.hasValidCoordinates(pos.latitude, pos.longitude)) {
        _showSnackBar('Could not read a valid location', Colors.red);
        return;
      }

      if (!mounted) return;
      setState(() {
        _latitude = double.parse(pos.latitude.toStringAsFixed(6));
        _longitude = double.parse(pos.longitude.toStringAsFixed(6));
        // one source at a time: GPS replaces any pasted link
        _mapUrlController.clear();
        _mapUrlError = null;
      });
    } catch (e) {
      debugPrint('❌ Error getting location: $e');
      _showSnackBar(
        'Could not get your location. Try again or paste a map link.',
        Colors.red,
      );
    } finally {
      if (mounted) setState(() => _isGettingLocation = false);
    }
  }

  Widget _buildMapLocationSection() {
    final isDark = _isDark;
    final borderColor = isDark ? Colors.grey[700]! : Colors.grey[300]!;
    final hasCoords = MapLinkUtils.hasValidCoordinates(_latitude, _longitude);
    final linkCheck = MapLinkUtils.check(_mapUrlController.text);
    final hasLink = linkCheck.ok && linkCheck.uri != null;

    return Card(
      color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Map Location',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: isDark ? Colors.white : Colors.black87,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Optional. Customers can open your business in Google Maps.',
              style: TextStyle(
                fontSize: 12,
                color: isDark ? Colors.white60 : Colors.grey[600],
              ),
            ),
            const SizedBox(height: 16),

            // ---------- Use current location ----------
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _isGettingLocation ? null : _useCurrentLocation,
                icon: _isGettingLocation
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.my_location, size: 18),
                label: Text(
                  _isGettingLocation
                      ? 'Getting location...'
                      : 'Use my current location',
                ),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  side: BorderSide(color: borderColor),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ),

            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(child: Divider(color: borderColor)),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Text(
                    'or paste a map link',
                    style: TextStyle(
                      fontSize: 12,
                      color: isDark ? Colors.white60 : Colors.grey[600],
                    ),
                  ),
                ),
                Expanded(child: Divider(color: borderColor)),
              ],
            ),
            const SizedBox(height: 12),

            // ---------- Paste a link ----------
            TextFormField(
              controller: _mapUrlController,
              style: TextStyle(color: isDark ? Colors.white : Colors.black87),
              keyboardType: TextInputType.url,
              autocorrect: false,
              enableSuggestions: false,
              maxLength: MapLinkUtils.maxUrlLength,
              onChanged: _onMapUrlChanged,
              decoration: InputDecoration(
                labelText: 'Google Maps / WhatsApp location link',
                hintText: 'https://maps.app.goo.gl/...',
                hintStyle: TextStyle(
                  color: isDark ? Colors.white70 : Colors.grey,
                ),
                prefixIcon: Icon(
                  Icons.link,
                  color: isDark ? Colors.white70 : Colors.grey,
                ),
                suffixIcon: _mapUrlController.text.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.clear),
                        tooltip: 'Clear',
                        onPressed: _clearMapLocation,
                      ),
                counterText: '',
                errorText: _mapUrlError,
                errorMaxLines: 3,
                errorStyle: TextStyle(
                  color: isDark ? Colors.red[300] : Colors.red,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: borderColor),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: borderColor),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(
                    color: AppTheme.primary,
                    width: 2,
                  ),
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
                  vertical: 10,
                ),
                fillColor: isDark ? const Color(0xFF2A2A2A) : Colors.white,
                filled: true,
              ),
            ),

            // ---------- Status + test ----------
            if (hasCoords || hasLink) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.green.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: Colors.green.withValues(alpha: 0.3),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.check_circle,
                          size: 16,
                          color: Colors.green,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            hasCoords
                                ? 'Location set: ${MapLinkUtils.formatCoordinate(_latitude!)}, ${MapLinkUtils.formatCoordinate(_longitude!)}'
                                : 'Map link accepted (${linkCheck.uri!.host})',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: isDark
                                  ? Colors.green[300]
                                  : Colors.green[800],
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (!hasCoords && hasLink) ...[
                      const SizedBox(height: 4),
                      Text(
                        'This link has no coordinates inside it. It will still '
                        'open in Maps.',
                        style: TextStyle(
                          fontSize: 11,
                          color: isDark ? Colors.white60 : Colors.grey[600],
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        OpenInMapsButton(
                          latitude: _latitude,
                          longitude: _longitude,
                          mapUrl: _mapUrlController.text,
                          label: 'Test in Maps',
                        ),
                        const SizedBox(width: 8),
                        TextButton.icon(
                          onPressed: _clearMapLocation,
                          icon: const Icon(Icons.delete_outline, size: 16),
                          label: const Text('Remove'),
                          style: TextButton.styleFrom(
                            foregroundColor: isDark
                                ? Colors.red[300]
                                : Colors.red,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],

            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.shield_outlined,
                  size: 12,
                  color: isDark ? Colors.white38 : Colors.grey[500],
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Only Google Maps, Apple Maps, OpenStreetMap and Waze '
                    'links are accepted.',
                    style: TextStyle(
                      fontSize: 10,
                      color: isDark ? Colors.white38 : Colors.grey[500],
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ============================================
  // BUSINESS HOURS (EDIT MODE)
  // ============================================

  Widget _buildBusinessHoursCard() {
    final isDark = _isDark;
    final showUserTime =
        !_isSameTimezone && _openTimeLocal != null && _closeTimeLocal != null;

    return Card(
      color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Business Hours',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: isDark ? Colors.white : Colors.black87,
              ),
            ),
            const SizedBox(height: 8),

            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.primary.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.public,
                        size: 14,
                        color: AppTheme.primary,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'Business: ${_getSalonTimezoneDisplay()}',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: isDark ? Colors.white : Colors.black87,
                        ),
                      ),
                    ],
                  ),
                ),
                if (!_isSameTimezone)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.teal.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.person_pin_circle,
                          size: 14,
                          color: Colors.teal,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'You: ${_getUserTimezoneDisplay()}',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: isDark ? Colors.white : Colors.black87,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'Times below are the BUSINESS\'s own time '
              '(${_getSalonTimezoneDisplay()}).',
              style: TextStyle(
                fontSize: 11,
                color: isDark ? Colors.white60 : Colors.grey,
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: TimePickerField(
                    label: 'Open Time',
                    initialTime: _openTimeLocal,
                    isRequired: true,
                    onTimeSelected: (time) {
                      setState(() => _openTimeLocal = time);
                    },
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: TimePickerField(
                    label: 'Close Time',
                    initialTime: _closeTimeLocal,
                    isRequired: true,
                    onTimeSelected: (time) {
                      setState(() => _closeTimeLocal = time);
                    },
                  ),
                ),
              ],
            ),

            // ✅ NEW: open must be before close
            if (!_hoursValid) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  const Icon(Icons.error_outline, size: 14, color: Colors.red),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Close time must be after open time',
                      style: TextStyle(
                        fontSize: 12,
                        color: isDark ? Colors.red[300] : Colors.red,
                      ),
                    ),
                  ),
                ],
              ),
            ],

            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: isDark ? const Color(0xFF2A2A2A) : Colors.grey[100],
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.info_outline,
                        size: 14,
                        color: isDark ? Colors.white70 : Colors.grey,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Business hours: ${_openTimeLocal?.format(context) ?? '—'} - ${_closeTimeLocal?.format(context) ?? '—'} ($_salonTimezone)',
                          style: TextStyle(
                            fontSize: 10,
                            color: isDark ? Colors.white70 : Colors.grey,
                          ),
                        ),
                      ),
                    ],
                  ),
                  // ✅ the same hours on the user's clock (reference only)
                  if (showUserTime) ...[
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Icon(
                          Icons.phone_android,
                          size: 12,
                          color: isDark ? Colors.blue[300] : Colors.blue[700],
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Your time: ${_salonToUser(_openTimeLocal!).format(context)} - ${_salonToUser(_closeTimeLocal!).format(context)} ($_userTimezone)',
                            style: TextStyle(
                              fontSize: 10,
                              fontStyle: FontStyle.italic,
                              color: isDark
                                  ? Colors.blue[300]
                                  : Colors.blue[700],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ============================================
  // CURRENCY CARD (EDIT MODE)
  // ============================================

  Widget _buildCurrencyCard() {
    final isDark = _isDark;

    return Card(
      color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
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
                    color: Colors.teal.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.currency_exchange,
                    color: Colors.teal,
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  'Currency',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: isDark ? Colors.white : Colors.black87,
                  ),
                ),
                const Spacer(),
                if (_currencyLocked)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.orange.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.lock,
                          size: 10,
                          color: isDark
                              ? Colors.orange[300]
                              : Colors.orange[800],
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'Locked',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: isDark
                                ? Colors.orange[300]
                                : Colors.orange[800],
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              _currencyLocked
                  ? 'This business already has services, offers or bookings, so the currency can not be changed.'
                  : 'All prices of this business use this currency. It can not be changed once services or bookings exist.',
              style: TextStyle(
                fontSize: 12,
                color: isDark ? Colors.white60 : Colors.grey,
              ),
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<String>(
              key: ValueKey('cur_$_salonCurrencyCode'),
              initialValue: _salonCurrencyCode,
              isExpanded: true,
              style: TextStyle(
                color: isDark ? Colors.white : Colors.black87,
                fontSize: 15,
              ),
              decoration: InputDecoration(
                prefixIcon: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Center(
                    widthFactor: 1.0,
                    child: Text(
                      _salonCurrencySymbol,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: isDark ? Colors.white70 : Colors.grey,
                      ),
                    ),
                  ),
                ),
                prefixIconConstraints: const BoxConstraints(
                  minWidth: 60,
                  minHeight: 20,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(
                    color: isDark ? Colors.grey[700]! : Colors.grey[300]!,
                  ),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(
                    color: isDark ? Colors.grey[700]! : Colors.grey[300]!,
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(
                    color: AppTheme.primary,
                    width: 2,
                  ),
                ),
                filled: true,
                fillColor: isDark ? const Color(0xFF2A2A2A) : Colors.white,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 12,
                ),
              ),
              items: _supportedCurrencies.map((currency) {
                return DropdownMenuItem<String>(
                  value: currency['code'],
                  child: Row(
                    children: [
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${currency['code']} - ${currency['name']}',
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: isDark ? Colors.white : Colors.black87,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              }).toList(),
              // ✅ null = disabled while the currency is locked
              onChanged: _currencyLocked
                  ? null
                  : (value) {
                      if (value != null) {
                        final selected = _supportedCurrencies.firstWhere(
                          (c) => c['code'] == value,
                        );
                        setState(() {
                          _salonCurrencyCode = value;
                          _salonCurrencySymbol = selected['symbol']!;
                        });
                      }
                    },
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.teal.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.teal.withValues(alpha: 0.2)),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.info_outline,
                    size: 14,
                    color: isDark ? Colors.teal[300] : Colors.teal[700],
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Currently saved in DB: $_dbCurrencyCode ($_dbCurrencySymbol). '
                      'Saving will set it to $_salonCurrencyCode ($_salonCurrencySymbol).',
                      style: TextStyle(
                        fontSize: 11,
                        color: isDark ? Colors.teal[300] : Colors.teal[700],
                      ),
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

  // ============================================
  // EDIT MODE — step 2: REVIEW
  // ============================================

  Widget _buildReviewTile({
    required IconData icon,
    required String title,
    required String value,
    required VoidCallback onEdit,
  }) {
    final isDark = _isDark;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isDark ? Colors.grey[700]! : Colors.grey[200]!,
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
                  style: TextStyle(
                    fontSize: 12,
                    color: isDark ? Colors.white60 : Colors.grey[600],
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: isDark ? Colors.white : Colors.black87,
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
    final phoneE164 = _buildE164();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // _buildStepHeader(
        //   'Review & Save',
        //   'Check everything below, then tap "Save Changes" to finish.',
        // ),
        _buildReviewTile(
          icon: Icons.store,
          title: 'Business Name',
          value: _nameController.text.trim().isEmpty
              ? 'Not set'
              : _nameController.text.trim(),
          onEdit: () => _goToStep(0),
        ),
        _buildReviewTile(
          icon: Icons.category,
          title: 'Business Type',
          value: _selectedBusinessTypeNames ?? 'Not set',
          onEdit: () => _goToStep(0),
        ),
        _buildReviewTile(
          icon: Icons.link,
          title: 'Social Links',
          value: _social.summary,
          onEdit: () => _goToStep(0),
        ),
        _buildReviewTile(
          icon: Icons.location_on,
          title: 'Location',
          value: _composeFullAddress().isEmpty
              ? 'Not set'
              : _composeFullAddress(),
          onEdit: () => _goToStep(1),
        ),
        _buildReviewTile(
          icon: Icons.pin_drop,
          title: 'Map Location',
          value: _mapLocationSummary(),
          onEdit: () => _goToStep(1),
        ),
        _buildReviewTile(
          icon: Icons.phone,
          title: 'Phone',
          value: phoneE164 ?? 'Not set',
          onEdit: () => _goToStep(1),
        ),
        _buildReviewTile(
          icon: Icons.access_time,
          title: 'Business Hours & Currency',
          value:
              '${_openTimeLocal?.format(context) ?? '—'} - ${_closeTimeLocal?.format(context) ?? '—'} ($_salonTimezone) · $_salonCurrencyCode ($_salonCurrencySymbol)',
          onEdit: () => _goToStep(2),
        ),
        _buildReviewTile(
          icon: Icons.public,
          title: 'Business Timezone',
          value: _getSalonTimezoneDisplay(),
          onEdit: () => _goToStep(2),
        ),
        const SizedBox(height: 8),
        _buildInfoBanner(
          'Tapping "Save Changes" will update the business with the details above. Business hours are saved in the business\'s own timezone ($_salonTimezone).',
          Icons.info_outline,
          AppTheme.primary,
        ),
      ],
    );
  }

  // ============================================
  // STEP CONTENT (EDIT MODE)
  // ============================================

  Widget _buildStep0() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // _buildStepHeader(
        //   'Basic & Contact Information',
        //   'Edit your business\'s core details and how customers can reach you.',
        // ),
        _buildCoverSection(),
        Transform.translate(
          offset: const Offset(16, -40),
          child: Align(
            alignment: Alignment.topLeft,
            child: _buildLogoSeparate(),
          ),
        ),
        const SizedBox(height: 16),
        Card(
          color: _isDark ? const Color(0xFF1E1E1E) : Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Basic Information',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: _isDark ? Colors.white : Colors.black87,
                  ),
                ),
                const SizedBox(height: 16),
                _buildTextField(
                  controller: _nameController,
                  label: 'Business Name *',
                  hint: 'Enter business name',
                  icon: Icons.store,
                  rebuildOnChange: true,
                ),
                const SizedBox(height: 12),
                // ✅ Business type (loaded from DB)
                _buildBusinessTypeSelector(),
                if (_isSpaSelected) ...[
                  const SizedBox(height: 12),
                  SpaComplianceSection(
                    showConfirmation: _needsConfirmation,
                    confirmed: _nonSexualConfirmed,
                    onConfirmedChanged: (v) =>
                        setState(() => _nonSexualConfirmed = v),
                    licenceFile: _licenceFile,
                    onLicencePicked: (f) => setState(() => _licenceFile = f),
                    hasSavedLicence: _licencePath != null,
                  ),
                ],
                const SizedBox(height: 12),
                _buildTextField(
                  controller: _descriptionController,
                  label: 'Description',
                  hint: 'Tell about your business',
                  icon: Icons.description,
                  maxLines: 3,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        SocialLinksFields(
          controller: _social,
          onChanged: () => setState(() {}),
        ),
      ],
    );
  }

  // ============================================
  // STEP 1: LOCATION  (address, map and contact)
  // ============================================
  Widget _buildStepLocation() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Card(
          color: _isDark ? const Color(0xFF1E1E1E) : Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Location',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: _isDark ? Colors.white : Colors.black87,
                  ),
                ),
                const SizedBox(height: 16),
                _buildCountryField(),
                const SizedBox(height: 12),
                // ✅ Province → District → City (dropdowns from the locations
                // table; plain text fields when a country has no data)
                _buildLocationFields(),
                const SizedBox(height: 12),
                _buildTextField(
                  controller: _addressController,
                  label: 'Address',
                  hint: 'Enter address',
                  icon: Icons.location_on,
                  maxLines: 2,
                ),
                const SizedBox(height: 8),
                Text(
                  'Country and city help customers find your business with filters',
                  style: TextStyle(
                    fontSize: 11,
                    color: _isDark ? Colors.white70 : Colors.grey[500],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        // ✅ Map location (current location or a pasted map link)
        _buildMapLocationSection(),
        const SizedBox(height: 16),
        Card(
          color: _isDark ? const Color(0xFF1E1E1E) : Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Contact Information',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: _isDark ? Colors.white : Colors.black87,
                  ),
                ),
                const SizedBox(height: 16),
                // ✅ Country code picker + phone number
                _buildPhoneField(),
                const SizedBox(height: 12),
                _buildTextField(
                  controller: _emailController,
                  label: 'Email Address',
                  hint: 'Enter email address (e.g., business@example.com)',
                  icon: Icons.email,
                  keyboardType: TextInputType.emailAddress,
                  isEmail: true,
                ),
                const SizedBox(height: 8),
                Text(
                  'Phone and email are optional but recommended',
                  style: TextStyle(
                    fontSize: 11,
                    color: _isDark ? Colors.white70 : Colors.grey[500],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildStep1() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // _buildStepHeader(
        //   'Business Hours & Currency',
        //   'Edit your working hours. Times are the business\'s own time ($_salonTimezone).',
        // ),
        _buildBusinessHoursCard(),
        const SizedBox(height: 16),
        _buildCurrencyCard(),
      ],
    );
  }

  Widget _buildStepContent() {
    switch (_currentStep) {
      case 0:
        return _buildStep0();
      case 1:
        return _buildStepLocation();
      case 2:
        return _buildStep1();
      case 3:
        return _buildReviewStep();
      default:
        return const SizedBox();
    }
  }

  // ============================================
  // STEP INDICATOR (EDIT MODE)
  // ============================================

  static const List<Map<String, dynamic>> _stepMeta = [
    {'label': 'Basic', 'icon': Icons.store},
    {'label': 'Location', 'icon': Icons.location_on},
    {'label': 'Hours', 'icon': Icons.access_time},
    {'label': 'Review', 'icon': Icons.check_circle},
  ];

  Widget _buildStepIndicatorRow() {
    final isMobile = !_isWeb;

    return Container(
      color: _isDark ? const Color(0xFF1E1E1E) : Colors.white,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        padding: EdgeInsets.symmetric(
          horizontal: isMobile ? 12 : 20,
          vertical: isMobile ? 12 : 16,
        ),
        child: Row(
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
                  width: isMobile ? 18 : 30,
                  height: 2,
                  color: _furthestStep > i
                      ? AppTheme.primary
                      : Colors.grey[300],
                ),
            ],
          ],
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
      onTap: canTap ? () => _goToStep(step) : null,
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
          if (!isMobile) ...[
            const SizedBox(height: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 10,
                color: isActive
                    ? AppTheme.primary
                    : (isDark ? Colors.white60 : Colors.grey[500]),
                fontWeight: isActive ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ============================================
  // STEP ACTIONS (EDIT MODE)
  // ============================================

  Widget _buildStepActions() {
    final isDark = _isDark;
    final isLastStep = _currentStep == 3;
    final canProceed = _canProceedFromStep(_currentStep);
    final busy = _isSaving || _isUploadingLogo || _isUploadingCover;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Row(
          children: [
            if (_currentStep > 0) ...[
              Expanded(
                child: OutlinedButton(
                  onPressed: busy ? null : () => setState(() => _currentStep--),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    side: BorderSide(
                      color: isDark ? Colors.grey[700]! : Colors.grey[300]!,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: const FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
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
                onPressed: busy
                    ? null
                    : () {
                        if (!canProceed) {
                          _showSnackBar(
                            _stepRequirementMessage(_currentStep),
                            Colors.orange,
                          );
                          return;
                        }
                        if (isLastStep) {
                          _onSavePressed();
                        } else {
                          setState(() {
                            _currentStep++;
                            if (_currentStep > _furthestStep) {
                              _furthestStep = _currentStep;
                            }
                          });
                        }
                      },
                style: ElevatedButton.styleFrom(
                  backgroundColor: canProceed
                      ? AppTheme.primary
                      : (isDark ? Colors.grey[800] : Colors.grey[300]),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: busy
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              color: Colors.white,
                              strokeWidth: 2,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Flexible(
                            child: Text(
                              _isUploadingLogo || _isUploadingCover
                                  ? 'Uploading...'
                                  : 'Saving...',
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
                              isLastStep ? 'Save Changes' : 'Continue',
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Icon(
                              isLastStep ? Icons.save : Icons.arrow_forward,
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

  void _showSnackBar(String msg, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: color,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  // ============================================
  // SCREEN CONTENT (shared by mobile + web layouts)
  // ============================================

  Widget _buildScreenContent(bool isWeb) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_isEditMode) _buildStepIndicatorRow(),
        if (_isEditMode)
          Padding(
            padding: EdgeInsets.all(isWeb ? 32 : 16),
            child: _buildStepContent(),
          )
        else
          _buildViewContent(),
        if (_isEditMode)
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
    );
  }

  /// ✅ WEB: the Scrollbar + ScrollView span the FULL screen width, so the
  /// scrollbar sits at the far-right edge of the screen. The 1000px
  /// centering is applied INSIDE the scroll view (content looks the same).
  Widget _buildWebBody(bool isWeb) {
    return Scrollbar(
      controller: _scrollController,
      thumbVisibility: true,
      trackVisibility: true,
      thickness: 8.0,
      radius: const Radius.circular(10),
      scrollbarOrientation: ScrollbarOrientation.right,
      child: SingleChildScrollView(
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1000),
            child: _buildScreenContent(isWeb),
          ),
        ),
      ),
    );
  }

  /// Mobile layout (unchanged)
  Widget _buildMobileBody(bool isWeb) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: double.infinity),
        child: SingleChildScrollView(child: _buildScreenContent(isWeb)),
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
    _isWeb = isWeb;
    _isDark = isDark;

    // Loading state
    if (!_isTimezoneLoaded || _isLoading) {
      return Scaffold(
        backgroundColor: isDark ? const Color(0xFF121212) : Colors.white,
        appBar: AppBar(
          title: Text(_isEditMode ? 'Edit Business' : 'Business Details'),
          backgroundColor: AppTheme.primary,
          foregroundColor: Colors.white,
          elevation: 0,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back, color: Colors.white),
            onPressed: () => Navigator.pop(context),
            tooltip: 'Back',
          ),
        ),
        body: const Center(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 40,
                  height: 40,
                  child: CircularProgressIndicator(),
                ),
                SizedBox(height: 16),
                Text('Loading business data...'),
              ],
            ),
          ),
        ),
      );
    }

    if (_loadFailed) {
      return Scaffold(
        backgroundColor: isDark ? const Color(0xFF121212) : Colors.white,
        appBar: AppBar(
          title: const Text('Business'),
          backgroundColor: AppTheme.primary,
          foregroundColor: Colors.white,
          elevation: 0,
        ),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.wifi_off, size: 56, color: Colors.grey[500]),
              const SizedBox(height: 16),
              Text(
                'Could not load the business',
                style: TextStyle(color: isDark ? Colors.white : Colors.black87),
              ),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                onPressed: () {
                  setState(() {
                    _loadFailed = false;
                    _isLoading = true;
                  });
                  _initializeWithTimezone();
                },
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

    // ✅ PopScope:
    //   VIEW mode → canPop: true  (back leaves the screen as before)
    //   EDIT mode → canPop: false (phone / browser back → _handleBack():
    //               previous step, or "Discard changes?" on the first step)
    return PopScope(
      canPop: !_isEditMode,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        _handleBack();
      },
      child: Scaffold(
        backgroundColor: isDark ? const Color(0xFF121212) : Colors.white,
        appBar: _isEditMode
            ? AppBar(
                title: const Text(
                  'Edit Business',
                  style: TextStyle(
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
                actions: [
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white),
                    tooltip: 'Cancel',
                    onPressed: _isSaving ? null : _onCancelPressed,
                  ),
                  IconButton(
                    icon: const Icon(Icons.save, color: Colors.white),
                    tooltip: 'Save',
                    onPressed: _isSaving ? null : _onSavePressed,
                  ),
                ],
              )
            : null,
        body: SafeArea(
          top: _isEditMode,
          child: Container(
            color: isDark ? const Color(0xFF121212) : Colors.grey[50],
            child: Stack(
              fit: StackFit.expand,
              children: [
                isWeb ? _buildWebBody(isWeb) : _buildMobileBody(isWeb),
                // ✅ WEB view mode: back button at the far-left edge of the
                // SCREEN (edit mode already has it in the AppBar)
                if (isWeb && !_isEditMode)
                  Positioned(
                    top: MediaQuery.paddingOf(context).top + 12,
                    left: 16,
                    child: _buildViewCircleButton(
                      icon: Icons.arrow_back,
                      tooltip: 'Back',
                      onTap: () => Navigator.pop(context),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ============================================
// Simple value object for view-mode rows
// ============================================
class _ViewRow {
  final String label;
  final String value;
  const _ViewRow({required this.label, required this.value});
}