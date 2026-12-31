import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../services/timezone_service.dart';
import '../../services/currency_service.dart';
import '../../services/currency_settings_service.dart';
import '../../extensions/context_extensions.dart';
import '../../widgets/offer_rules_ui.dart';
import '../../widgets/report_business_button.dart';
import '../../widgets/review_safety.dart';
import '../../widgets/salon_share_post.dart';
import '../../widgets/social_links.dart';
import '../../utils/map_link_utils.dart';
import 'salon_reviews_screen.dart';

class SalonProfileScreen extends StatefulWidget {
  final Map<String, dynamic> salon;

  const SalonProfileScreen({super.key, required this.salon});

  @override
  State<SalonProfileScreen> createState() => _SalonProfileScreenState();
}

class _SalonProfileScreenState extends State<SalonProfileScreen> {
  final supabase = Supabase.instance.client;

  /// Starts as the map passed in, then filled with the full row from the DB
  /// (some callers, e.g. "My Businesses", pass only a few columns).
  late final Map<String, dynamic> _salon = Map<String, dynamic>.from(
    widget.salon,
  );

  /// rebuilds the "All Offers" bottom sheet (it is a separate route)
  final ValueNotifier<int> _offersTick = ValueNotifier<int>(0);

  bool _userCheckFailed = false;
  bool _isTogglingFollow = false;
  bool _menuLoadFailed = false;

  // ✅ Web scroll controller (scrollbar at the far-right screen edge)
  final ScrollController _scrollController = ScrollController();

  double _averageRating = 0.0;
  int _totalReviews = 0;
  bool _isLoadingRating = true;
  bool _isFollowing = false;
  int _followersCount = 0;

  List<Map<String, dynamic>> _offers = [];
  bool _isLoadingOffers = true;

  final Set<int> _claimingOfferIds = {};

  // ==================== TIMEZONE VARIABLES ====================
  static const String _kDefaultSalonTimezone = 'Asia/Colombo';
  static const String _kDefaultCurrency = 'LKR';
  String _salonTimezone = _kDefaultSalonTimezone;
  String _userTimezone = '';

  // CURRENCY (salon + user + exchange rate)
  String _salonCurrencyCode = 'LKR';
  String _userCurrencyCode = _kDefaultCurrency;
  double? _exchangeRate;
  final CurrencyService _currencyService = CurrencyService.instance;
  final CurrencySettingsService _currencySettings =
      CurrencySettingsService.instance;

  bool _isTimezoneLoaded = false;

  /// true while the business is waiting for review / not approved
  bool _isUnavailable = false;

  String _openTimeLocal = '';
  String _closeTimeLocal = '';

  // ==================== USER STATUS CACHE ====================
  bool _isUserActive = false;
  bool _isUserLoaded = false;

  // ==================== SERVICE MENU ====================
  late Future<List<Map<String, dynamic>>> _menuTreeFuture;
  final Map<String, Map<String, dynamic>> _selectedBookingItems = {};

  final List<Map<String, dynamic>> _menuIconSuggestions = [
    {'icon': Icons.content_cut, 'name': 'content_cut'},
    {'icon': Icons.face, 'name': 'face'},
    {'icon': Icons.face_retouching_natural, 'name': 'face_retouching_natural'},
    {'icon': Icons.spa, 'name': 'spa'},
    {'icon': Icons.handshake, 'name': 'handshake'},
    {'icon': Icons.build, 'name': 'build'},
    {'icon': Icons.brush, 'name': 'brush'},
    {'icon': Icons.water_drop, 'name': 'water_drop'},
    {'icon': Icons.masks, 'name': 'masks'},
    {'icon': Icons.spa_outlined, 'name': 'spa_outlined'},
  ];

  // ============================================================
  // SALON "NOW" — consistent timezone reference
  // ============================================================
  DateTime get _salonNow {
    final tz = _salonTimezone.isNotEmpty
        ? _salonTimezone
        : _kDefaultSalonTimezone;
    try {
      return TimezoneService.getNowInTimezone(tz);
    } catch (e) {
      debugPrint('❌ Error getting salon now: $e');
      return DateTime.now();
    }
  }

  /// Check if user timezone differs from salon timezone
  bool get _isDifferentTimezone {
    if (_salonTimezone.isEmpty || _userTimezone.isEmpty) return false;
    return _salonTimezone != _userTimezone;
  }

  /// Check if user currency differs from salon currency
  bool get _showApprox {
    return _exchangeRate != null &&
        _exchangeRate! > 0 &&
        _userCurrencyCode != _salonCurrencyCode;
  }

  @override
  void initState() {
    super.initState();
    _menuTreeFuture = _loadCategoryTree();
    _initialize();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _offersTick.dispose();
    super.dispose();
  }

  // ==================== INITIALIZATION ====================

  Future<void> _initialize() async {
    await _initializeTimezone();
    await _loadSalonInfo(); // Load salon TZ + currency + user currency + rate
    await Future.wait([
      _loadUserStatus(),
      _loadSalonDetails(),
      _checkIfFollowing(),
      _loadFollowersCount(),
    ]);
    await _loadSalonOffers();
  }

  Future<void> _initializeTimezone() async {
    await TimezoneService.initialize();

    _userTimezone = TimezoneService.getCurrentTimezone();
    if (_userTimezone.isEmpty) {
      _userTimezone = _kDefaultSalonTimezone;
    }

    debugPrint('User timezone: $_userTimezone');
  }

  /// Load salon timezone + currency + user currency + exchange rate
  Future<void> _loadSalonInfo() async {
    // Defaults BEFORE query
    _salonTimezone = _kDefaultSalonTimezone;
    _salonCurrencyCode = _kDefaultCurrency;

    // Load user currency (from profiles)
    try {
      _userCurrencyCode = await _currencySettings.getUserCurrency();
      debugPrint('User currency: $_userCurrencyCode');
    } catch (e) {
      debugPrint('⚠️ Failed to load user currency: $e');
      _userCurrencyCode = _kDefaultCurrency;
    }

    try {
      final salonId = _salon['id'];
      if (salonId == null) {
        if (!mounted) return;
        await _loadExchangeRate();
        setState(() {
          _isTimezoneLoaded = true;
        });
        _convertSalonHoursToLocal();
        return;
      }

      final response = await supabase
          .from('salons')
          .select(
            'name, address, phone, email, description, logo_url, cover_url, '
            'open_time, close_time, timezone, currency_code, currency_symbol, '
            'review_status, country_code, latitude, longitude, map_url',
          )
          .eq('id', salonId is int ? salonId : int.parse(salonId.toString()))
          .maybeSingle();

      if (!mounted) return;

      // a signed-in user gets no row when the business is hidden
      _isUnavailable = response == null
          ? supabase.auth.currentUser != null
          : response['review_status'] != 'approved';

      if (response != null) {
        response.forEach((key, value) {
          if (value != null) _salon[key] = value;
        });

        final tz = response['timezone'] as String?;
        if (tz != null && tz.isNotEmpty) {
          _salonTimezone = tz;
        }

        final currCode = response['currency_code'] as String?;
        if (currCode != null && currCode.isNotEmpty) {
          _salonCurrencyCode = currCode;
        }
      }

      // Load exchange rate for this salon → user currency
      await _loadExchangeRate();

      _convertSalonHoursToLocal();

      if (!mounted) return;
      setState(() {
        _isTimezoneLoaded = true;
      });

      debugPrint(
        'Salon: TZ=$_salonTimezone, Currency=$_salonCurrencyCode, '
        'User currency=$_userCurrencyCode, Rate=$_exchangeRate',
      );
    } catch (e) {
      debugPrint('❌ Error loading salon info: $e');

      // Load rate anyway (with default currency)
      await _loadExchangeRate();

      _convertSalonHoursToLocal();

      if (!mounted) return;
      setState(() {
        _isTimezoneLoaded = true;
      });
    }
  }

  /// NEW: Load exchange rate (salon → user)
  Future<void> _loadExchangeRate() async {
    if (!mounted) return;

    // Same currency → no rate needed
    if (_salonCurrencyCode == _userCurrencyCode) {
      if (mounted) {
        setState(() {
          _exchangeRate = 1.0;
        });
      }
      debugPrint('ℹ️ Same currency, rate = 1.0');
      return;
    }

    try {
      final rate = await _currencySettings.getExchangeRate(
        fromCurrency: _salonCurrencyCode,
        toCurrency: _userCurrencyCode,
      );

      if (!mounted) return;
      setState(() {
        _exchangeRate = rate;
      });

      debugPrint(
        'Exchange rate: 1 $_salonCurrencyCode = '
        '${rate?.toStringAsFixed(6) ?? "?"} $_userCurrencyCode',
      );
    } catch (e) {
      debugPrint('⚠️ Failed to load exchange rate: $e');
      if (!mounted) return;
      setState(() {
        _exchangeRate = null;
      });
    }
  }

  Future<void> _loadUserStatus() async {
    try {
      _userCheckFailed = false;
      final user = supabase.auth.currentUser;
      if (user == null) {
        if (!mounted) return;
        setState(() {
          _isUserActive = false;
          _isUserLoaded = true;
        });
        return;
      }

      final customerCheck = await supabase
          .from('user_roles')
          .select('status, roles!inner(name)')
          .eq('user_id', user.id)
          .eq('roles.name', 'customer')
          .maybeSingle();

      if (customerCheck == null || customerCheck['status'] != 'active') {
        debugPrint('⚠️ User is not an active customer');
        if (!mounted) return;
        setState(() {
          _isUserActive = false;
          _isUserLoaded = true;
        });
        return;
      }

      final profileCheck = await supabase
          .from('profiles')
          .select('is_active, is_blocked')
          .eq('id', user.id)
          .maybeSingle();

      if (profileCheck != null) {
        if (profileCheck['is_blocked'] == true) {
          debugPrint('⚠️ User account is blocked');
          if (!mounted) return;
          setState(() {
            _isUserActive = false;
            _isUserLoaded = true;
          });
          return;
        }
        if (profileCheck['is_active'] == false) {
          debugPrint('⚠️ User profile is inactive');
          if (!mounted) return;
          setState(() {
            _isUserActive = false;
            _isUserLoaded = true;
          });
          return;
        }
      }

      if (!mounted) return;
      setState(() {
        _isUserActive = true;
        _isUserLoaded = true;
      });
      debugPrint('✅ User is active and has customer role');
    } catch (e) {
      debugPrint('❌ Error loading user status: $e');
      if (!mounted) return;
      setState(() {
        _userCheckFailed = true; // network problem, NOT an inactive account
        _isUserActive = false;
        _isUserLoaded = true;
      });
    }
  }

  /// true when opened from the owner / employee dashboard
  bool get _isStaffView => widget.salon['staff_view'] == true;

  /// true only for an active customer (or the staff view)
  Future<bool> _ensureActiveUser() async {
    if (_isStaffView) return true;

    if (!_isUserLoaded || _userCheckFailed) {
      final retrying = _userCheckFailed;
      await _loadUserStatus();
      if (retrying && !_userCheckFailed) await _checkIfFollowing();
    }
    if (!mounted) return false;
    if (_userCheckFailed) {
      _showSnackBar(
        'Could not check your account. Check your connection and try again.',
        Colors.orange,
      );
      return false;
    }
    if (!_isUserActive) {
      _showSnackBar(
        'Your account is not active. Please contact support.',
        Colors.red,
      );
      return false;
    }
    return true;
  }

  // ==================== TIMEZONE CONVERSION ====================

  void _convertSalonHoursToLocal() {
    try {
      final openTimeUtc = _salon['open_time']?.toString() ?? '09:00:00';
      final closeTimeUtc = _salon['close_time']?.toString() ?? '18:00:00';

      _openTimeLocal = _utcToSalonTimeString(openTimeUtc);
      _closeTimeLocal = _utcToSalonTimeString(closeTimeUtc);
    } catch (e) {
      debugPrint('❌ Error converting hours: $e');
      _openTimeLocal = _formatTimeString(
        _salon['open_time']?.toString() ?? '09:00:00',
      );
      _closeTimeLocal = _formatTimeString(
        _salon['close_time']?.toString() ?? '18:00:00',
      );
    }
  }

  String _utcToSalonTimeString(String utcTime) {
    try {
      final tz = _salonTimezone.isNotEmpty
          ? _salonTimezone
          : _kDefaultSalonTimezone;
      return TimezoneService.utcToLocalTimeRecurringWithTimezone(utcTime, tz);
    } catch (e) {
      debugPrint('Error converting UTC to salon time: $e');
      return _formatTimeString(utcTime);
    }
  }

  String _utcToUserTimeString(String utcTime) {
    if (!_isDifferentTimezone) return '';
    if (_userTimezone.isEmpty) return '';
    try {
      return TimezoneService.utcToLocalTimeRecurringWithTimezone(
        utcTime,
        _userTimezone,
      );
    } catch (e) {
      return '';
    }
  }

  String _formatTimeString(String timeStr) {
    try {
      final parts = timeStr.split(':');
      final hour = int.parse(parts[0]);
      final minute = int.parse(parts[1]);
      final period = hour >= 12 ? 'PM' : 'AM';
      final displayHour = hour % 12 == 0 ? 12 : hour % 12;
      return '$displayHour:${minute.toString().padLeft(2, '0')} $period';
    } catch (e) {
      return timeStr;
    }
  }

  bool _isOpenNow() {
    try {
      final now = _salonNow;
      final nowMinutes = now.hour * 60 + now.minute;

      TimeOfDay parseTime(String timeStr) {
        final parts = timeStr.split(' ');
        final hourMinute = parts[0].split(':');
        final period = parts[1];
        int hour = int.parse(hourMinute[0]);
        if (period == 'PM' && hour != 12) hour += 12;
        if (period == 'AM' && hour == 12) hour = 0;
        return TimeOfDay(hour: hour, minute: int.parse(hourMinute[1]));
      }

      final openTime = parseTime(_openTimeLocal);
      final closeTime = parseTime(_closeTimeLocal);

      final openMinutes = openTime.hour * 60 + openTime.minute;
      final closeMinutes = closeTime.hour * 60 + closeTime.minute;

      if (closeMinutes < openMinutes) {
        return nowMinutes >= openMinutes || nowMinutes <= closeMinutes;
      }
      return nowMinutes >= openMinutes && nowMinutes <= closeMinutes;
    } catch (e) {
      debugPrint('Error checking open status: $e');
      return true;
    }
  }

  // ============================================================
  // CURRENCY HELPERS
  // ============================================================

  String _formatPrice(dynamic price) {
    return _currencyService.format(
      price: price,
      currencyCode: _salonCurrencyCode,
    );
  }

  /// NEW: User currency format
  String _formatUserPrice(dynamic price) {
    return _currencyService.format(
      price: price,
      currencyCode: _userCurrencyCode,
    );
  }

  String get _salonCurrencySymbol =>
      _currencyService.getSymbol(_salonCurrencyCode);

  // ==================== DATA LOADING ====================

  Future<void> _loadSalonDetails() async {
    try {
      final reviews = await supabase
          .from('reviews')
          .select('overall_rating')
          .eq('salon_id', _salon['id'])
          .eq('status', 'published');

      if (!mounted) return;

      if (reviews.isNotEmpty) {
        double total = 0;
        for (var review in reviews) {
          total += (review['overall_rating'] as num?)?.toDouble() ?? 0;
        }
        setState(() {
          _averageRating = total / reviews.length;
          _totalReviews = reviews.length;
          _isLoadingRating = false;
        });
      } else {
        setState(() {
          _averageRating = 0;
          _totalReviews = 0;
          _isLoadingRating = false;
        });
      }
    } catch (e) {
      debugPrint('Error loading reviews: $e');
      if (!mounted) return;
      setState(() => _isLoadingRating = false);
    }
  }

  Future<void> _loadFollowersCount() async {
    try {
      final followers = await supabase
          .from('salon_followers')
          .select('id')
          .eq('salon_id', _salon['id']);

      if (!mounted) return;
      setState(() {
        _followersCount = followers.length;
      });
    } catch (e) {
      debugPrint('Error loading followers: $e');
      if (!mounted) return;
      setState(() => _followersCount = 0);
    }
  }

  Future<void> _loadSalonOffers() async {
    try {
      final user = supabase.auth.currentUser;
      // loose lower bound only (exact check = offerClaimBlock on the card);
      // no valid_from filter: happy-hour offers are listed before they start
      final looseToday = DateTime.now()
          .toUtc()
          .subtract(const Duration(days: 1))
          .toIso8601String()
          .split('T')[0];

      final offers = await supabase
          .from('offers')
          .select('''
            id,
            title,
            description,
            discount_type,
            discount_value,
            points_required,
            valid_from,
            valid_to,
            image_url,
            usage_limit,
            used_count,
            $kOfferRuleColumns,
            offer_services (
              service_id,
              variant_id,
              services:service_id (id, name),
              service_variants:variant_id (id, salon_gender_id, salon_age_category_id)
            )
          ''')
          .eq('salon_id', _salon['id'])
          .eq('is_active', true)
          .gte('valid_to', looseToday)
          .order('points_required', ascending: true);

      Map<int, String> claimStatus = {};
      if (user != null && offers.isNotEmpty) {
        try {
          final offerIds = offers.map<int>((o) => o['id'] as int).toList();
          final claims = await supabase
              .from('customer_offers')
              .select('offer_id, status')
              .eq('customer_id', user.id)
              .inFilter('offer_id', offerIds);

          for (var claim in claims) {
            claimStatus[claim['offer_id'] as int] = claim['status'] as String;
          }
        } catch (e) {
          debugPrint('Error loading claims: $e');
        }
      }

      final genderIds = <int>{};
      final ageIds = <int>{};
      for (final o in offers) {
        final svcList = o['offer_services'] as List? ?? [];
        for (final os in svcList) {
          final variant = os['service_variants'];
          if (variant != null) {
            final gid = variant['salon_gender_id'] as int?;
            final aid = variant['salon_age_category_id'] as int?;
            if (gid != null) genderIds.add(gid);
            if (aid != null) ageIds.add(aid);
          }
        }
      }

      final Map<int, String> genderMap = {};
      if (genderIds.isNotEmpty) {
        final genders = await supabase
            .from('salon_genders')
            .select('id, display_name')
            .inFilter('id', genderIds.toList());
        for (var g in genders) {
          genderMap[g['id'] as int] = g['display_name']?.toString() ?? '';
        }
      }

      final Map<int, String> ageMap = {};
      if (ageIds.isNotEmpty) {
        final ages = await supabase
            .from('salon_age_categories')
            .select('id, display_name')
            .inFilter('id', ageIds.toList());
        for (var a in ages) {
          ageMap[a['id'] as int] = a['display_name']?.toString() ?? '';
        }
      }

      final enriched = offers.map<Map<String, dynamic>>((o) {
        final offer = Map<String, dynamic>.from(o);
        final svcList = (offer['offer_services'] as List? ?? []);
        final scopeParts = <String>[];

        for (final os in svcList) {
          final service = os['services'];
          final variant = os['service_variants'];
          final serviceName = service?['name']?.toString() ?? 'Service';

          if (variant == null) {
            scopeParts.add(serviceName);
          } else {
            final gid = variant['salon_gender_id'] as int?;
            final aid = variant['salon_age_category_id'] as int?;
            final gender = gid != null ? (genderMap[gid] ?? '') : '';
            final age = aid != null ? (ageMap[aid] ?? '') : '';
            final labelParts = <String>[];
            if (gender.isNotEmpty) labelParts.add(gender);
            if (age.isNotEmpty) labelParts.add(age);
            final vLabel = labelParts.isEmpty
                ? 'Standard'
                : labelParts.join(' ');
            scopeParts.add('$serviceName · $vLabel');
          }
        }

        offer['scope_summary'] = scopeParts.isEmpty
            ? 'All services'
            : scopeParts.join(', ');
        offer['claim_status'] = claimStatus[offer['id'] as int];
        return offer;
      }).toList();

      if (!mounted) return;
      setState(() {
        _offers = enriched;
        _isLoadingOffers = false;
      });
      _offersTick.value++;
    } catch (e) {
      debugPrint('Error loading offers: $e');
      if (!mounted) return;
      setState(() => _isLoadingOffers = false);
    }
  }

  Future<void> _checkIfFollowing() async {
    try {
      final user = supabase.auth.currentUser;
      if (user == null) {
        if (!mounted) return;
        setState(() => _isFollowing = false);
        return;
      }

      if (!_isUserLoaded) {
        await _loadUserStatus();
      }

      if (!_isUserActive) {
        if (!mounted) return;
        setState(() => _isFollowing = false);
        return;
      }

      final result = await supabase
          .from('salon_followers')
          .select()
          .eq('customer_id', user.id)
          .eq('salon_id', _salon['id'])
          .maybeSingle();

      if (!mounted) return;
      setState(() {
        _isFollowing = result != null;
      });
    } catch (e) {
      debugPrint('Error checking follow status: $e');
      if (!mounted) return;
      setState(() => _isFollowing = false);
    }
  }

  Future<void> _toggleFollow() async {
    if (_isTogglingFollow) return;
    _isTogglingFollow = true;
    try {
      final user = supabase.auth.currentUser;
      if (user == null) {
        _showSnackBar('Please login to follow businesses', Colors.orange);
        return;
      }

      // after a failed check this only refreshes the real follow state
      final wasFailed = _userCheckFailed;
      if (!await _ensureActiveUser()) return;
      if (wasFailed) return;

      if (_isFollowing) {
        await supabase
            .from('salon_followers')
            .delete()
            .eq('customer_id', user.id)
            .eq('salon_id', _salon['id']);

        if (!mounted) return;
        setState(() {
          _isFollowing = false;
          _followersCount--;
        });
        _offersTick.value++;
        _showSnackBar('Unfollowed ${_salon['name']}', Colors.grey);
      } else {
        await supabase.from('salon_followers').insert({
          'customer_id': user.id,
          'salon_id': _salon['id'],
        });

        if (!mounted) return;
        setState(() {
          _isFollowing = true;
          _followersCount++;
        });
        _offersTick.value++;
        _showSnackBar('Following ${_salon['name']}', Colors.green);
      }
    } catch (e) {
      debugPrint('Error toggling follow: $e');
      _showSnackBar('Could not update. Please try again.', Colors.red);
    } finally {
      _isTogglingFollow = false;
    }
  }

  Future<void> _openWhatsApp() async {
    if (!await _ensureActiveUser()) return;

    final phone = _salon['phone'];
    if (phone == null || phone.toString().isEmpty) {
      _showSnackBar('Phone number not available', Colors.orange);
      return;
    }

    final number = _toWhatsAppNumber(phone.toString());
    if (number == null) {
      _showSnackBar(
        'This phone number has no country code',
        Colors.orange,
      );
      return;
    }
    await _openLink(
      Uri.parse('https://wa.me/$number'),
      'Could not open WhatsApp',
    );
  }

  /// salons.country_code -> (dial code, shortest mobile number without it)
  static const Map<String, (String, int)> _dialCodes = {
    'LK': ('94', 9),
    'IN': ('91', 10),
    'PK': ('92', 10),
    'BD': ('880', 10),
    'NP': ('977', 10),
    'MV': ('960', 7),
    'AE': ('971', 9),
    'SA': ('966', 9),
    'QA': ('974', 8),
    'KW': ('965', 8),
    'OM': ('968', 8),
    'BH': ('973', 8),
    'SG': ('65', 8),
    'MY': ('60', 9),
    'TH': ('66', 9),
    'ID': ('62', 9),
    'PH': ('63', 10),
    'VN': ('84', 9),
    'CN': ('86', 11),
    'HK': ('852', 8),
    'JP': ('81', 10),
    'KR': ('82', 9),
    'AU': ('61', 9),
    'NZ': ('64', 8),
    'GB': ('44', 10),
    'IE': ('353', 9),
    'DE': ('49', 10),
    'FR': ('33', 9),
    'IT': ('39', 9),
    'ES': ('34', 9),
    'NL': ('31', 9),
    'CH': ('41', 9),
    'SE': ('46', 9),
    'NO': ('47', 8),
    'DK': ('45', 8),
    'US': ('1', 10),
    'CA': ('1', 10),
    'ZA': ('27', 9),
    'KE': ('254', 9),
    'NG': ('234', 10),
    'EG': ('20', 10),
    'BR': ('55', 10),
  };

  /// wa.me needs digits only, starting with the country code.
  /// Returns null when the country cannot be worked out.
  String? _toWhatsAppNumber(String phone) {
    // "+44 (0)20 ..." -> the (0) is not dialled from abroad
    final raw = phone
        .replaceAll('(0)', '')
        .replaceAll(RegExp(r'[^0-9+]'), '');
    var digits = raw.replaceAll('+', '');

    // already international
    if (raw.startsWith('+')) return digits;
    if (digits.startsWith('00')) return digits.substring(2);

    final country = (_salon['country_code']?.toString() ?? 'LK')
        .trim()
        .toUpperCase();
    final entry = _dialCodes[country];
    if (entry == null) return null;
    final (dial, minLength) = entry;

    // country code typed without "+"
    if (digits.startsWith(dial) && digits.length >= dial.length + minLength) {
      return digits;
    }
    // local number: drop the leading 0 (Italy keeps it)
    if (country != 'IT' && digits.startsWith('0')) {
      digits = digits.substring(1);
    }
    return '$dial$digits';
  }

  Future<void> _openLink(Uri url, String errorMessage) async {
    try {
      final opened = await launchUrl(url, mode: LaunchMode.externalApplication);
      if (!opened) _showSnackBar(errorMessage, Colors.orange);
    } catch (e) {
      debugPrint('Error opening $url: $e');
      _showSnackBar(errorMessage, Colors.red);
    }
  }

  void _emailBusiness() {
    _openLink(
      Uri(scheme: 'mailto', path: _salon['email'].toString()),
      'Could not open an email app',
    );
  }

  /// The owner saved a pin (current location) or a map link
  bool get _hasMapPin =>
      (_salon['latitude'] != null && _salon['longitude'] != null) ||
      (_salon['map_url']?.toString().isNotEmpty ?? false);

  Future<void> _openMap() async {
    // the exact place first; a search by name and address otherwise
    if (_hasMapPin) {
      final ok = await MapLinkUtils.openLocation(
        latitude: (_salon['latitude'] as num?)?.toDouble(),
        longitude: (_salon['longitude'] as num?)?.toDouble(),
        mapUrl: _salon['map_url']?.toString() ?? '',
      );
      if (ok) return;
    }
    await _openLink(
      Uri.https('www.google.com', '/maps/search/', {
        'api': '1',
        'query': '${_salon['name'] ?? ''} ${_salon['address'] ?? ''}',
      }),
      'Could not open maps',
    );
  }

  // the public page: Facebook / WhatsApp show a preview for this link
  String get _publicLink => 'https://www.beautibooker.com/s/${_salon['id']}';

  Future<void> _copyLink() async {
    await Clipboard.setData(ClipboardData(text: _publicLink));
    if (!mounted) return;
    _showSnackBar('Link copied', Colors.green);
  }

  Future<void> _openShareUrl(Uri url) async {
    try {
      if (await launchUrl(url, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // handled below
    }
    await _copyLink();
  }

  // "Post": cover, logo and service list shared as one picture
  Future<void> _showSharePost() async {
    final menu = await _menuTreeFuture;
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => SalonShareDialog(
        salon: _salon,
        menu: menu,
        rating: _averageRating,
        reviews: _totalReviews,
        link: _publicLink,
        formatPrice: _formatPrice,
      ),
    );
  }

  // Share button: our own dialog, because "Copy link" cannot be added to
  // the system share dialog
  void _showShareDialog() {
    final link = _publicLink;
    final text = '${_salon['name'] ?? ''} $link'.trim();

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.cardColor,
      constraints: const BoxConstraints(maxWidth: 500),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) {
        Widget option(
          IconData icon,
          String label,
          Color color,
          VoidCallback onTap,
        ) {
          return InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () {
              Navigator.pop(sheetContext);
              onTap();
            },
            child: SizedBox(
              width: 84,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircleAvatar(
                      radius: 26,
                      backgroundColor: color,
                      child: Icon(icon, color: Colors.white),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      label,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        color: context.textColor,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Share',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: context.textColor,
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    option(
                      Icons.image,
                      'Post',
                      Colors.purple,
                      _showSharePost,
                    ),
                    option(
                      Icons.chat,
                      'WhatsApp',
                      const Color(0xFF25D366),
                      () => _openShareUrl(
                        Uri.https('wa.me', '/', {'text': text}),
                      ),
                    ),
                    option(
                      Icons.facebook,
                      'Facebook',
                      const Color(0xFF1877F2),
                      // The Facebook app opens an EMPTY post for sharer.php
                      // links, so phones use the system dialog (pick
                      // Facebook there). The web uses sharer.php.
                      kIsWeb
                          ? () => _openShareUrl(
                              Uri.https(
                                'www.facebook.com',
                                '/sharer/sharer.php',
                                {'u': link},
                              ),
                            )
                          : _shareBusiness,
                    ),
                    option(
                      Icons.send,
                      'Telegram',
                      const Color(0xFF229ED9),
                      () => _openShareUrl(
                        Uri.https('t.me', '/share/url', {'url': link}),
                      ),
                    ),
                    option(Icons.link, 'Copy link', Colors.grey, _copyLink),
                    option(
                      Icons.more_horiz,
                      'More',
                      context.primaryColor,
                      _shareBusiness,
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  // "More": the system share dialog with every other installed app
  Future<void> _shareBusiness() async {
    final link = _publicLink;

    // iPad needs an anchor for the share popover
    final box = context.findRenderObject() as RenderBox?;

    try {
      await SharePlus.instance.share(
        ShareParams(
          text: link,
          subject: _salon['name']?.toString(),
          sharePositionOrigin:
              box == null ? null : box.localToGlobal(Offset.zero) & box.size,
          // browsers without a share dialog: copy instead of opening email
          mailToFallbackEnabled: false,
        ),
      );
    } catch (_) {
      await Clipboard.setData(ClipboardData(text: link));
      if (!mounted) return;
      _showSnackBar('Link copied', Colors.green);
    }
  }

  Future<void> _openReviews() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SalonReviewsScreen(
          salonId: int.parse(_salon['id'].toString()),
          salonName: _salon['name']?.toString() ?? 'Business',
        ),
      ),
    );
  }

  bool _blockIfUnavailable() {
    if (!_isUnavailable) return false;
    _showSnackBar(
      'This business is not available for booking right now.',
      Colors.orange,
    );
    return true;
  }

  void _startBookingFlow() => _openBooking(vip: false);

  void _navigateToVipBooking() => _openBooking(vip: true);

  Future<void> _openBooking({
    required bool vip,
    bool withSelected = false,
  }) async {
    if (_isStaffView) {
      if (widget.salon[vip ? 'can_vip' : 'can_book'] != true) {
        _showSnackBar(
          'You do not have permission to book for customers.',
          Colors.orange,
        );
        return;
      }
    } else if (_blockIfUnavailable()) {
      return;
    }

    try {
      if (supabase.auth.currentUser == null) {
        _showSnackBar(
          vip
              ? 'Please login to book VIP appointments'
              : 'Please login to book appointments',
          Colors.orange,
        );
        return;
      }

      if (!await _ensureActiveUser()) return;
      if (!mounted) return;
      if (withSelected && _selectedBookingItems.isEmpty) return;

      final extra = Map<String, dynamic>.from(_salon)
        ..remove('staff_view')
        ..remove('can_book')
        ..remove('can_vip');
      if (_isStaffView) extra['staff_mode'] = true;
      if (withSelected) {
        extra['preselected_services'] = _selectedBookingItems.values.toList();
        extra['skip_to_date'] = true;
      }

      await context.push(
        vip ? '/customer/vip-booking' : '/customer/booking-flow',
        extra: extra,
      );

      // ready for the next walk-in customer
      if (mounted && _isStaffView) setState(_selectedBookingItems.clear);
    } catch (e) {
      debugPrint('❌ Navigation error: $e');
      _showSnackBar('Error starting booking. Please try again.', Colors.red);
    }
  }

  // ============================================================
  // ✅ OFFER CLAIM
  // ============================================================

  Future<void> _claimOffer(Map<String, dynamic> offer) async {
    final offerId = offer['id'] as int;

    if (_claimingOfferIds.contains(offerId)) return;

    try {
      final user = supabase.auth.currentUser;
      if (user == null) {
        _showSnackBar('Please login to claim offers', Colors.orange);
        return;
      }

      if (!await _ensureActiveUser()) return;

      if (!_isFollowing) {
        _showSnackBar(
          'Please follow ${_salon['name'] ?? 'this business'} to claim offers',
          Colors.orange,
        );
        return;
      }

      final claimStatus = offer['claim_status'];
      if (claimStatus == 'active') {
        _showSnackBar('You have already claimed this offer', Colors.orange);
        return;
      }
      if (claimStatus == 'used') {
        _showSnackBar('You have already used this offer', Colors.red);
        return;
      }

      // expired / not started / fully used (salon timezone)
      final block = offerClaimBlock(
        offer,
        offerSalonToday(_salon['timezone']?.toString()),
      );
      if (block != null) {
        _showSnackBar(block.message, Colors.red);
        return;
      }

      final pointsRequired = (offer['points_required'] as num?)?.toInt() ?? 0;

      if (pointsRequired > 0) {
        try {
          final loyaltyResult = await supabase.rpc(
            'get_customer_loyalty_for_salon',
            params: {
              'p_customer_id': user.id,
              'p_salon_id': _salon['id'],
            },
          );

          final userPoints = (loyaltyResult is Map)
              ? (loyaltyResult['current_points'] as num?)?.toInt() ?? 0
              : 0;

          if (userPoints < pointsRequired) {
            _showSnackBar(
              'You need $pointsRequired points at this business to claim',
              Colors.orange,
            );
            return;
          }
        } catch (e) {
          debugPrint('⚠️ Error checking salon loyalty: $e');
        }
      }

      if (!mounted) return;
      final confirmed = await _showClaimConfirmDialog(offer);
      if (confirmed != true) return;

      setState(() => _claimingOfferIds.add(offerId));
      _offersTick.value++;

      final response = await supabase.rpc(
        'claim_offer',
        params: {'p_offer_id': offerId},
      );

      if (!mounted) return;
      setState(() => _claimingOfferIds.remove(offerId));
      _offersTick.value++;

      final result = response is Map ? response : <String, dynamic>{};
      if (result['success'] == true) {
        _showSnackBar('✅ "${offer['title']}" claimed!', Colors.green);
        await _loadSalonOffers();
      } else {
        final msg = (result['message'] ?? 'Failed to claim offer').toString();
        _showSnackBar(msg, Colors.red);
        await _loadSalonOffers();
      }
    } catch (e) {
      debugPrint('Error claiming offer: $e');
      if (mounted) {
        setState(() => _claimingOfferIds.remove(offerId));
        _offersTick.value++;
        _showSnackBar('Error claiming offer. Please try again.', Colors.red);
      }
    }
  }

  Future<bool?> _showClaimConfirmDialog(Map<String, dynamic> offer) {
    final pointsRequired = offer['points_required'] ?? 0;

    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        backgroundColor: context.backgroundColor,
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: context.primaryColor.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                _offerEmoji(offer),
                style: const TextStyle(fontSize: 24),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                offer['title'],
                style: context.titleLarge.copyWith(color: context.textColor),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              offer['description'] ?? '',
              style: context.bodyMedium.copyWith(
                color: context.secondaryTextColor,
              ),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: context.isDarkMode
                    ? Colors.grey.withValues(alpha: 0.1)
                    : Colors.grey[50],
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                children: [
                  Text(
                    _getDiscountText(offer),
                    style: context.titleLarge.copyWith(
                      color: context.primaryColor,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Scope: ${offer['scope_summary']}',
                    textAlign: TextAlign.center,
                    style: context.bodySmall.copyWith(
                      color: context.secondaryTextColor,
                    ),
                  ),
                  if (pointsRequired > 0) ...[
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.star, color: Colors.amber, size: 16),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            '$pointsRequired points required at this business',
                            style: context.bodySmall.copyWith(
                              color: context.secondaryTextColor,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Icon(Icons.date_range, size: 14, color: Colors.grey[500]),
                const SizedBox(width: 4),
                Text(
                  'Valid until: ${DateFormat('MMM dd, yyyy').format(DateTime.parse(offer['valid_to']))}',
                  style: context.bodySmall.copyWith(color: Colors.grey[500]),
                ),
              ],
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: context.primaryColor,
              foregroundColor: Colors.white,
            ),
            child: const Text('Apply Offer'),
          ),
        ],
      ),
    );
  }

  Future<void> _showAllOffersDialog() async {
    if (!await _ensureActiveUser()) return;
    if (!mounted) return;
    _showAllOffersBottomSheet();
  }

  void _showAllOffersBottomSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.backgroundColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => DraggableScrollableSheet(
        initialChildSize: 0.8,
        minChildSize: 0.5,
        maxChildSize: 0.95,
        expand: false,
        builder: (context, scrollController) => Column(
          children: [
            Container(
              margin: const EdgeInsets.symmetric(vertical: 12),
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: context.isDarkMode ? Colors.grey[700] : Colors.grey[300],
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'All Offers',
                style: context.titleLarge.copyWith(color: context.textColor),
              ),
            ),
            Expanded(
              child: ValueListenableBuilder<int>(
                valueListenable: _offersTick,
                builder: (context, tick, child) => ListView.builder(
                  controller: scrollController,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: _offers.length,
                  itemBuilder: (context, index) => Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    child: _buildOfferCard(_offers[index], index),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ============================================================
  // HELPER METHODS
  // ============================================================

  /// ✅ Offer discount text with approx (if fixed amount)
  String _getDiscountText(Map<String, dynamic> offer) {
    if (offer['discount_type'] == 'percentage') {
      return '${offer['discount_value']}% OFF';
    } else if (offer['discount_type'] == 'fixed') {
      final value = (offer['discount_value'] as num?)?.toDouble() ?? 0;
      final salonText = '$_salonCurrencySymbol${offer['discount_value']} OFF';

      // ✅ Add approx in user currency
      if (_showApprox && value > 0) {
        final userValue = value * _exchangeRate!;
        return '$salonText\n≈ ${_formatUserPrice(userValue)} OFF';
      }
      return salonText;
    } else {
      return 'FREE';
    }
  }

  /// image_url may hold an emoji or a link; never print the link as text
  String _offerEmoji(Map<String, dynamic> offer) {
    final raw = offer['image_url']?.toString() ?? '';
    if (raw.isNotEmpty && !raw.startsWith('http')) return raw;
    return _getOfferIcon(offer['discount_type']);
  }

  String _getOfferIcon(String? discountType) {
    switch (discountType) {
      case 'percentage':
        return '💰';
      case 'fixed':
        return '💵';
      case 'free_service':
        return '🎁';
      default:
        return '🏷️';
    }
  }

  Color _getOfferColor(int index) {
    final colors = [
      const Color(0xFFFF6B8B),
      Colors.purple.shade400,
      Colors.blue.shade400,
      Colors.green.shade400,
      Colors.orange.shade400,
    ];
    return colors[index % colors.length];
  }

  void _showSnackBar(String message, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: color,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  // ==================== UI BUILDERS ====================

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.of(context).size.width;
    final isWeb = screenWidth > 800;
    final isTablet = screenWidth > 600 && screenWidth <= 800;
    final contentWidth = isWeb ? 1000.0 : double.infinity;

    final openTime = _openTimeLocal.isNotEmpty ? _openTimeLocal : '09:00 AM';
    final closeTime = _closeTimeLocal.isNotEmpty ? _closeTimeLocal : '06:00 PM';
    final isOpen = _isOpenNow();

    if (!_isTimezoneLoaded) {
      return Scaffold(
        backgroundColor: context.backgroundColor,
        appBar: AppBar(
          title: const Text('Business Profile'),
          backgroundColor: context.primaryColor,
          foregroundColor: Colors.white,
          elevation: 0,
        ),
        body: const Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              CircularProgressIndicator(color: Color(0xFFFF6B8B)),
              SizedBox(height: 16),
              Text('Loading...'),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: context.backgroundColor,
      body: LayoutBuilder(
        builder: (context, constraints) {
          if (isWeb) {
            // ✅ WEB: the Scrollbar + ScrollView span the FULL screen width
            // (scrollbar at the far-right edge of the screen). The 1000px
            // centered column is INSIDE the scroll view, so the content looks
            // exactly the same as before. The back button is drawn at the
            // far-left edge of the screen.
            return Stack(
              children: [
                Positioned.fill(
                  child: Container(
                    color: context.backgroundColor,
                    child: Scrollbar(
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
                          child: Container(
                            width: contentWidth,
                            decoration: BoxDecoration(
                              color: context.backgroundColor,
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.05),
                                  blurRadius: 20,
                                  offset: const Offset(0, 0),
                                ),
                              ],
                            ),
                            child: _buildContentColumn(
                              isWeb,
                              isTablet,
                              openTime,
                              closeTime,
                              isOpen,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(top: 40, left: 16, child: _buildBackButton()),
              ],
            );
          }
          return _buildContent(isWeb, isTablet, openTime, closeTime, isOpen);
        },
      ),
    );
  }

  /// Back button (same look as before). On WEB it is placed at the far-left
  /// edge of the screen (see build()); on mobile it sits inside the cover.
  Widget _buildBackButton() {
    return IconButton(
      icon: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.3),
          shape: BoxShape.circle,
        ),
        child: const Icon(Icons.arrow_back, color: Colors.white, size: 22),
      ),
      onPressed: _goBack,
    );
  }

  /// Opened from a link there is no previous screen to pop to.
  void _goBack() {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/customer');
    }
  }

  /// Mobile layout (unchanged): scrollable content
  Widget _buildContent(
    bool isWeb,
    bool isTablet,
    String openTime,
    String closeTime,
    bool isOpen,
  ) {
    return SingleChildScrollView(
      child: _buildContentColumn(isWeb, isTablet, openTime, closeTime, isOpen),
    );
  }

  Widget _buildContentColumn(
    bool isWeb,
    bool isTablet,
    String openTime,
    String closeTime,
    bool isOpen,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildCoverSection(isWeb),
        _buildLogoAndActionsSection(isWeb),
        Container(
          margin: const EdgeInsets.only(top: 20),
          child: Center(
            child: Container(
              constraints: BoxConstraints(
                maxWidth: isWeb ? 1000.0 : double.infinity,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildSalonInfoSection(
                    isWeb,
                    isTablet,
                    openTime,
                    closeTime,
                    isOpen,
                  ),
                  const SizedBox(height: 20),
                  _buildMenuTreeSection(isWeb),
                  const SizedBox(height: 32),
                  Divider(color: context.dividerColor, height: 1),
                  const SizedBox(height: 24),
                  _buildOffersSection(),
                  const SizedBox(height: 24),
                  _buildAboutSection(),
                  const SizedBox(height: 24),
                  _buildContactSection(),
                  if (_salon['id'] != null)
                    // shows nothing when the business has no links
                    SocialLinksBar(
                      salonId: int.parse(_salon['id'].toString()),
                      title: 'Follow Us',
                      padding: const EdgeInsets.fromLTRB(16, 24, 16, 0),
                    ),
                  const SizedBox(height: 16),
                                  if (_salon['id'] != null && !_isStaffView)
                    Center(
                      child: Wrap(
                        spacing: 8,
                        children: [
                          ReportBusinessButton(
                            salonId: int.parse(_salon['id'].toString()),
                          ),
                          BlockBusinessButton(
                            salonId: int.parse(_salon['id'].toString()),
                            onBlocked: () {
                              if (mounted) _goBack();
                            },
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 40),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  // ============================================================
  // COVER SECTION
  // ============================================================

  Widget _buildCoverSection(bool isWeb) {
    return Stack(
      children: [
        SizedBox(
          width: double.infinity,
          height: isWeb ? 350 : 280,
          child: _buildCoverImage(),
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
        // ✅ Mobile: back button inside the cover. On WEB it is drawn at the
        // far-left edge of the screen (see build()).
        if (!isWeb) Positioned(top: 40, left: 16, child: _buildBackButton()),
        Positioned(
          top: 40,
          right: 16,
          child: Row(
            children: [
              IconButton(
                icon: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.3),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.share, color: Colors.white, size: 22),
                ),
                onPressed: _showShareDialog,
              ),
              const SizedBox(width: 8),
              IconButton(
                icon: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.3),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    _isFollowing ? Icons.favorite : Icons.favorite_border,
                    color: _isFollowing ? Colors.red : Colors.white,
                    size: 22,
                  ),
                ),
                onPressed: _toggleFollow,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildLogoAndActionsSection(bool isWeb) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Transform.translate(
            offset: const Offset(0, -40),
            child: _buildLogo(),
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
                  _buildIconActionButton(
                    icon: Icons.calendar_today,
                    tooltip: 'Book Appointment',
                    color: context.primaryColor,
                    onTap: _startBookingFlow,
                  ),
                  const SizedBox(width: 8),
                  _buildIconActionButton(
                    icon: Icons.star,
                    tooltip: 'VIP Booking',
                    color: Colors.amber.shade700,
                    onTap: _navigateToVipBooking,
                  ),
                  const SizedBox(width: 8),
                  _buildWhatsAppButton(),
                  const SizedBox(width: 8),
                  _buildFollowButton(),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildIconActionButton({
    required IconData icon,
    required String tooltip,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: color,
        shape: const CircleBorder(),
        elevation: 2,
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          child: Container(
            width: 44,
            height: 44,
            alignment: Alignment.center,
            child: Icon(icon, color: Colors.white, size: 22),
          ),
        ),
      ),
    );
  }

  Widget _buildSalonInfoSection(
    bool isWeb,
    bool isTablet,
    String openTime,
    String closeTime,
    bool isOpen,
  ) {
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
              _salon['name'] ?? 'Business',
              style: context.headlineMedium.copyWith(color: context.textColor),
            ),
            if (_isUnavailable) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  const Icon(
                    Icons.info_outline,
                    size: 16,
                    color: Colors.orange,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'This business is not available for booking right now.',
                      style: context.bodySmall.copyWith(color: Colors.orange),
                    ),
                  ),
                ],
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
                      _buildStarRating(_averageRating),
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
                      color: context.isDarkMode
                          ? Colors.white30
                          : Colors.grey[400],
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
            if (_salon['id'] != null)
              TextButton.icon(
                style: TextButton.styleFrom(padding: EdgeInsets.zero),
                onPressed: _openReviews,
                icon: const Icon(Icons.reviews_outlined, size: 18),
                label: const Text('See reviews'),
              ),
            const SizedBox(height: 12),
            if (_salon['address'] != null)
              Row(
                children: [
                  Icon(
                    Icons.location_on,
                    size: 16,
                    color: context.secondaryTextColor,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _salon['address'],
                      style: context.bodyMedium.copyWith(
                        color: context.secondaryTextColor,
                      ),
                    ),
                  ),
                ],
              ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 16,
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
                          '$openTime - $closeTime',
                          style: context.bodyMedium.copyWith(
                            color: context.secondaryTextColor,
                          ),
                        ),
                        if (_isDifferentTimezone)
                          Text(
                            'Your time: ${_utcToUserTimeString(_salon['open_time']?.toString() ?? '09:00:00')} - ${_utcToUserTimeString(_salon['close_time']?.toString() ?? '18:00:00')}',
                            style: context.bodySmall.copyWith(
                              color: context.isDarkMode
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

  Widget _buildOffersSection() {
    if (_offers.isEmpty && !_isLoadingOffers) {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '🔥 Special Offers',
                style: context.titleLarge.copyWith(color: context.textColor),
              ),
              if (_offers.length > 2)
                TextButton(
                  onPressed: _showAllOffersDialog,
                  child: Text(
                    'View All',
                    style: context.bodyMedium.copyWith(
                      color: context.primaryColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
            ],
          ),
          if (!_isLoadingOffers && _offers.isNotEmpty && !_isFollowing) ...[
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.orange.withValues(alpha: 0.3)),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.info_outline,
                    size: 16,
                    color: Colors.orange,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Follow this business to claim its offers',
                      style: context.bodySmall.copyWith(
                        color: Colors.orange.shade800,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 16),
          _isLoadingOffers
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(32),
                    child: CircularProgressIndicator(color: Color(0xFFFF6B8B)),
                  ),
                )
              : SizedBox(
                  height: 410,
                  child: ListView.builder(
                    scrollDirection: Axis.horizontal,
                    itemCount: _offers.length > 3 ? 3 : _offers.length,
                    itemBuilder: (context, index) =>
                        _buildOfferCard(_offers[index], index),
                  ),
                ),
          const SizedBox(height: 20),
          Divider(color: context.dividerColor, height: 1),
        ],
      ),
    );
  }

  Widget _buildAboutSection() {
    if (_salon['description'] == null ||
        _salon['description'].toString().isEmpty) {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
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
              _salon['description'],
              style: context.bodyMedium.copyWith(
                color: context.secondaryTextColor,
                height: 1.5,
              ),
            ),
          ),
          const SizedBox(height: 24),
          Divider(color: context.dividerColor, height: 1),
        ],
      ),
    );
  }

  Widget _buildContactSection() {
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
              child: Column(
                children: [
                  if (_salon['phone'] != null &&
                      _salon['phone'].toString().isNotEmpty)
                    ListTile(
                      leading: Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: context.primaryColor.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          Icons.phone,
                          color: context.primaryColor,
                          size: 22,
                        ),
                      ),
                      title: Text(
                        'Phone',
                        style: context.bodyMedium.copyWith(
                          fontWeight: FontWeight.w600,
                          color: context.textColor,
                        ),
                      ),
                      subtitle: Text(
                        _salon['phone'],
                        style: context.bodySmall.copyWith(
                          color: context.secondaryTextColor,
                        ),
                      ),
                      trailing: Icon(
                        Icons.chevron_right,
                        size: 20,
                        color: context.secondaryTextColor,
                      ),
                      onTap: _openWhatsApp,
                    ),
                  if (_salon['email'] != null &&
                      _salon['email'].toString().isNotEmpty)
                    ListTile(
                      leading: Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: context.primaryColor.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          Icons.email,
                          color: context.primaryColor,
                          size: 22,
                        ),
                      ),
                      title: Text(
                        'Email',
                        style: context.bodyMedium.copyWith(
                          fontWeight: FontWeight.w600,
                          color: context.textColor,
                        ),
                      ),
                      subtitle: Text(
                        _salon['email'],
                        style: context.bodySmall.copyWith(
                          color: context.secondaryTextColor,
                        ),
                      ),
                      trailing: Icon(
                        Icons.chevron_right,
                        size: 20,
                        color: context.secondaryTextColor,
                      ),
                      onTap: _emailBusiness,
                    ),
                  if ((_salon['address']?.toString().isNotEmpty ?? false) ||
                      _hasMapPin)
                    ListTile(
                      leading: Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: context.primaryColor.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          Icons.location_on,
                          color: context.primaryColor,
                          size: 22,
                        ),
                      ),
                      title: Text(
                        'Address',
                        style: context.bodyMedium.copyWith(
                          fontWeight: FontWeight.w600,
                          color: context.textColor,
                        ),
                      ),
                      subtitle: Text(
                        (_salon['address']?.toString().isNotEmpty ?? false)
                            ? _salon['address'].toString()
                            : 'Open in maps',
                        style: context.bodySmall.copyWith(
                          color: context.secondaryTextColor,
                        ),
                      ),
                      trailing: Icon(
                        Icons.chevron_right,
                        size: 20,
                        color: context.secondaryTextColor,
                      ),
                      onTap: _openMap,
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ============================================================
  // HELPER WIDGETS
  // ============================================================

  Widget _buildLogo() {
    final screenWidth = MediaQuery.of(context).size.width;
    final isWeb = screenWidth > 800;
    final logoSize = isWeb ? 120.0 : 90.0;

    final logoUrl = _salon['logo_url'];
    final hasLogo = logoUrl != null && logoUrl.toString().isNotEmpty;

    return Container(
      width: logoSize,
      height: logoSize,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: context.isDarkMode ? Colors.grey[800]! : Colors.white,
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
            ? DecorationImage(image: NetworkImage(logoUrl), fit: BoxFit.cover)
            : null,
      ),
      child: !hasLogo
          ? Container(
              decoration: const BoxDecoration(
                color: Color(0xFFFF6B8B),
                shape: BoxShape.circle,
              ),
              child: Center(
                child: Text(
                  _salon['name']?.substring(0, 1).toUpperCase() ?? 'B',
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

  Widget _buildWhatsAppButton() {
    final phone = _salon['phone'];
    final hasPhone = phone != null && phone.toString().isNotEmpty;
    final enabled =
        _isUserLoaded && (_isUserActive || _userCheckFailed) && hasPhone;

    const whatsappGreen = Color(0xFF25D366);

    return Tooltip(
      message: 'WhatsApp',
      child: Material(
        color: Colors.transparent,
        shape: CircleBorder(
          side: BorderSide(
            color: enabled ? whatsappGreen : context.dividerColor,
            width: 1.5,
          ),
        ),
        child: InkWell(
          onTap: enabled ? _openWhatsApp : null,
          customBorder: const CircleBorder(),
          child: Container(
            width: 44,
            height: 44,
            alignment: Alignment.center,
            child: Icon(
              Icons.chat,
              size: 22,
              color: enabled ? whatsappGreen : context.secondaryTextColor,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFollowButton() {
    if (!_isUserLoaded) {
      return const SizedBox(
        width: 24,
        height: 24,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }

    if (supabase.auth.currentUser == null) {
      return ElevatedButton(
        onPressed: () => context.push('/login'),
        style: ElevatedButton.styleFrom(
          backgroundColor: context.primaryColor,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(30),
          ),
          elevation: 0,
        ),
        child: const Text('Login to Follow'),
      );
    }

    return ElevatedButton(
      onPressed: _toggleFollow,
      style: ElevatedButton.styleFrom(
        backgroundColor: _isFollowing
            ? (context.isDarkMode ? Colors.grey[800] : Colors.grey[200])
            : context.primaryColor,
        foregroundColor: _isFollowing
            ? context.secondaryTextColor
            : Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(30)),
        elevation: 0,
      ),
      child: Text(
        _isFollowing ? 'Following' : 'Follow',
        style: context.bodyMedium.copyWith(
          fontWeight: FontWeight.w600,
          color: _isFollowing ? context.secondaryTextColor : Colors.white,
        ),
      ),
    );
  }

  Widget _buildCoverImage() {
    final coverUrl = _salon['cover_url'];

    if (coverUrl != null && coverUrl.toString().isNotEmpty) {
      return Image.network(
        coverUrl,
        width: double.infinity,
        height: double.infinity,
        fit: BoxFit.cover,
        errorBuilder: (context, error, stackTrace) => _buildDefaultCover(),
      );
    }
    return _buildDefaultCover();
  }

  Widget _buildDefaultCover() {
    return Container(
      width: double.infinity,
      height: double.infinity,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: context.isDarkMode
              ? [
                  const Color(0xFFFF6B8B).withValues(alpha: 0.6),
                  const Color(0xFFFF9A9E).withValues(alpha: 0.7),
                  const Color(0xFFFF6B8B).withValues(alpha: 0.5),
                ]
              : [
                  const Color(0xFFFF6B8B).withValues(alpha: 0.8),
                  const Color(0xFFFF9A9E).withValues(alpha: 0.9),
                  const Color(0xFFFF6B8B),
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
            Text(
              _salon['name'] ?? 'Business',
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.bold,
                color: Colors.white.withValues(alpha: 0.9),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStarRating(double rating) {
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
            color: context.isDarkMode
                ? Colors.white30
                : Colors.amber.withValues(alpha: 0.7),
            size: 16,
          );
        }
      }),
    );
  }

  // ============================================================
  // ✅ OFFER CARD
  // ============================================================
  Widget _buildOfferCard(Map<String, dynamic> offer, int index) {
    final color = _getOfferColor(index);
    final salonToday = offerSalonToday(_salon['timezone']?.toString());
    final daysLeft = offerDaysLeft(offer, salonToday) ?? 0;
    final claimBlock = offerClaimBlock(offer, salonToday);

    final offerId = offer['id'] as int;
    final isClaiming = _claimingOfferIds.contains(offerId);
    final claimStatus = offer['claim_status'] as String?;
    final isClaimed = claimStatus == 'active';
    final isUsed = claimStatus == 'used';
    final scopeSummary = offer['scope_summary']?.toString() ?? '';

    final String buttonLabel;
    final bool buttonEnabled;
    if (!_isFollowing) {
      buttonLabel = 'Follow to Claim';
      buttonEnabled = false;
    } else if (isUsed) {
      buttonLabel = 'Used';
      buttonEnabled = false;
    } else if (isClaimed) {
      buttonLabel = 'Claimed';
      buttonEnabled = false;
    } else if (isClaiming) {
      buttonLabel = 'Claiming...';
      buttonEnabled = false;
    } else if (claimBlock != null) {
      buttonLabel = claimBlock.shortLabel;
      buttonEnabled = false;
    } else {
      buttonLabel = 'Claim Offer';
      buttonEnabled = true;
    }

    return Container(
      width: 280,
      margin: const EdgeInsets.only(right: 12),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: context.isDarkMode
              ? [color.withValues(alpha: 0.15), const Color(0xFF1E1E1E)]
              : [color.withValues(alpha: 0.1), Colors.white],
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withValues(alpha: 0.3)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: buttonEnabled ? () => _claimOffer(offer) : null,
          borderRadius: BorderRadius.circular(16),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 50,
                      height: 50,
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Center(
                        child: Text(
                          _offerEmoji(offer),
                          style: const TextStyle(fontSize: 28),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            offer['title'],
                            style: context.bodyLarge.copyWith(
                              fontWeight: FontWeight.bold,
                              color: context.isDarkMode ? Colors.white : color,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 4),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: color.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              _getDiscountText(offer),
                              style: context.bodySmall.copyWith(
                                fontWeight: FontWeight.w600,
                                color: color,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  offer['description'] ?? '',
                  style: context.bodySmall.copyWith(
                    color: context.isDarkMode
                        ? Colors.white60
                        : Colors.grey[600],
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),

                if (scopeSummary.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.miscellaneous_services, size: 11, color: color),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            scopeSummary,
                            style: context.bodySmall.copyWith(
                              color: color,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w500,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],

                const SizedBox(height: 8),
                OfferRulesPanel(
                  offer: offer,
                  color: color,
                  currencySymbol:
                      _salon['currency_symbol']?.toString() ?? '',
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    if ((offer['points_required'] ?? 0) > 0)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.amber.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.star,
                              color: Colors.amber,
                              size: 12,
                            ),
                            const SizedBox(width: 2),
                            Text(
                              '${offer['points_required']} pts',
                              style: context.bodySmall.copyWith(
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    const Spacer(),

                    if (isUsed || isClaimed)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: (isUsed ? Colors.grey : Colors.green)
                              .withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              isUsed ? Icons.check_circle : Icons.bookmark,
                              size: 10,
                              color: isUsed ? Colors.grey : Colors.green,
                            ),
                            const SizedBox(width: 2),
                            Text(
                              isUsed ? 'Used' : 'Claimed',
                              style: context.bodySmall.copyWith(
                                color: isUsed ? Colors.grey : Colors.green,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      )
                    else
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: daysLeft <= 3
                              ? Colors.red.withValues(alpha: 0.1)
                              : (context.isDarkMode
                                    ? Colors.white10
                                    : Colors.grey.withValues(alpha: 0.1)),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.access_time,
                              size: 10,
                              color: daysLeft <= 3
                                  ? Colors.red
                                  : (context.isDarkMode
                                        ? Colors.white60
                                        : Colors.grey[600]),
                            ),
                            const SizedBox(width: 2),
                            Text(
                              daysLeft < 0
                                  ? 'Expired'
                                  : (daysLeft == 0
                                        ? 'Last day'
                                        : '$daysLeft days left'),
                              style: context.bodySmall.copyWith(
                                color: daysLeft <= 3
                                    ? Colors.red
                                    : (context.isDarkMode
                                          ? Colors.white60
                                          : Colors.grey[600]),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: buttonEnabled ? () => _claimOffer(offer) : null,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: color,
                      foregroundColor: Colors.white,
                      disabledBackgroundColor: context.isDarkMode
                          ? Colors.grey[800]
                          : Colors.grey[300],
                      disabledForegroundColor: context.isDarkMode
                          ? Colors.white38
                          : Colors.grey[600],
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: isClaiming
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : Text(
                            buttonLabel,
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ============================================================
  // SERVICE MENU
  // ============================================================

  Widget _buildMenuTreeSection(bool isWeb) {
    final hPad = isWeb ? 20.0 : 10.0;

    final section = Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: context.cardColor,
        borderRadius: isWeb ? BorderRadius.circular(16) : null,
        border: isWeb
            ? Border.all(color: context.dividerColor)
            : Border.symmetric(
                horizontal: BorderSide(color: context.dividerColor),
              ),
        boxShadow: isWeb
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.05),
                  blurRadius: 10,
                  offset: const Offset(0, 2),
                ),
              ]
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            padding: EdgeInsets.fromLTRB(hPad, 22, hPad, 16),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  context.primaryColor.withValues(alpha: 0.12),
                  context.primaryColor.withValues(alpha: 0.0),
                ],
              ),
              borderRadius: isWeb
                  ? const BorderRadius.vertical(top: Radius.circular(16))
                  : null,
            ),
            child: Column(
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: context.primaryColor.withValues(alpha: 0.15),
                  ),
                  child: Icon(
                    Icons.menu_book_rounded,
                    color: context.primaryColor,
                    size: 26,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  'Service Menu',
                  textAlign: TextAlign.center,
                  style: context.titleLarge.copyWith(
                    color: context.textColor,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 6),
                Container(
                  width: 40,
                  height: 3,
                  decoration: BoxDecoration(
                    color: context.primaryColor,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Tick the options you want, then choose Regular or VIP booking',
                  textAlign: TextAlign.center,
                  style: context.bodySmall.copyWith(
                    color: context.secondaryTextColor,
                  ),
                ),
              ],
            ),
          ),

          Padding(
            padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 0),
            child: FutureBuilder<List<Map<String, dynamic>>>(
              future: _menuTreeFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(
                      child: CircularProgressIndicator(
                        color: Color(0xFFFF6B8B),
                      ),
                    ),
                  );
                }

                final tree = snapshot.data ?? [];
                if (tree.isEmpty && _menuLoadFailed) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Center(
                      child: TextButton.icon(
                        onPressed: () => setState(() {
                          _menuTreeFuture = _loadCategoryTree();
                        }),
                        icon: const Icon(Icons.refresh),
                        label: const Text('Could not load services. Retry'),
                      ),
                    ),
                  );
                }

                if (tree.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Center(
                      child: Text(
                        'No services available yet',
                        style: context.bodyMedium.copyWith(
                          color: context.secondaryTextColor,
                        ),
                      ),
                    ),
                  );
                }

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: tree
                      .map((cat) => _buildMenuCategoryBlock(cat))
                      .toList(),
                );
              },
            ),
          ),

          Divider(color: context.dividerColor, height: 1),

          Padding(
            padding: EdgeInsets.fromLTRB(hPad, 14, hPad, 16),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final isWide = constraints.maxWidth > 500;

                final regularButton = ElevatedButton.icon(
                  onPressed: _selectedBookingItems.isEmpty
                      ? null
                      : _bookSelectedServices,
                  icon: const Icon(Icons.calendar_today, size: 18),
                  label: Text(
                    _selectedBookingItems.isEmpty
                        ? 'Select to book'
                        : 'Book Selected (${_selectedBookingItems.length})',
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _selectedBookingItems.isEmpty
                        ? (context.isDarkMode
                              ? Colors.grey[800]
                              : Colors.grey[300])
                        : context.primaryColor,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                );

                final vipButton = ElevatedButton.icon(
                  onPressed: _selectedBookingItems.isEmpty
                      ? null
                      : _bookSelectedServicesVIP,
                  icon: const Icon(Icons.star, size: 18),
                  label: Text(
                    _selectedBookingItems.isEmpty
                        ? 'Select for VIP'
                        : 'VIP Book Selected (${_selectedBookingItems.length})',
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _selectedBookingItems.isEmpty
                        ? (context.isDarkMode
                              ? Colors.grey[800]
                              : Colors.grey[300])
                        : Colors.amber.shade700,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                );

                if (isWide) {
                  return Row(
                    children: [
                      Expanded(child: regularButton),
                      const SizedBox(width: 10),
                      Expanded(child: vipButton),
                    ],
                  );
                }

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    regularButton,
                    const SizedBox(height: 10),
                    vipButton,
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );

    if (isWeb) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: section,
      );
    }
    return section;
  }

  static const List<String> _serifFallback = [
    'Georgia',
    'Times New Roman',
    'serif',
  ];

  /// 45 → "45 min", 60 → "1 hr", 90 → "1 hr 30 min", 120 → "2 hrs".
  String _formatMenuDuration(int minutes) {
    final h = minutes ~/ 60;
    final m = minutes % 60;
    if (h == 0) return '$m min';
    final hText = h == 1 ? '1 hr' : '$h hrs';
    return m == 0 ? hText : '$hText $m min';
  }

  // CATEGORY: tinted section, centered serif italic heading, small
  // description under the name, underline (only categories get a line).
  Widget _buildMenuCategoryBlock(Map<String, dynamic> cat) {
    final color = _hexToMenuColor(cat['color']?.toString() ?? '#FF6B8B');
    final icon = _menuIconFromName(cat['icon_name'] as String?);
    final services = cat['services'] as List;
    final desc = (cat['description'] ?? '').toString().trim();

    return Container(
      margin: const EdgeInsets.only(top: 12, bottom: 4),
      padding: const EdgeInsets.fromLTRB(10, 12, 10, 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: context.isDarkMode ? 0.10 : 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.22)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Heading (centered)
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 19, color: color),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  cat['display_name']?.toString() ?? 'Category',
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: 'serif',
                    fontFamilyFallback: _serifFallback,
                    fontStyle: FontStyle.italic,
                    fontSize: 21,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.3,
                    color: color,
                  ),
                ),
              ),
            ],
          ),
          if (desc.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Center(
                child: Text(
                  desc,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10,
                    fontStyle: FontStyle.italic,
                    color: context.secondaryTextColor,
                  ),
                ),
              ),
            ),
          // Underline
          Container(
            margin: const EdgeInsets.only(top: 6, bottom: 12),
            height: 1.4,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  color.withValues(alpha: 0.1),
                  color.withValues(alpha: 0.9),
                  color.withValues(alpha: 0.1),
                ],
              ),
            ),
          ),
          for (int i = 0; i < services.length; i++)
            _buildMenuServiceBlock(
              services[i] as Map<String, dynamic>,
              color,
              i,
            ),
        ],
      ),
    );
  }

  // SERVICE: numbered, UPPERCASE bold, starts at the far left, no line.
  // Its variants start further to the right.
  Widget _buildMenuServiceBlock(
    Map<String, dynamic> service,
    Color catColor,
    int index,
  ) {
    final variants = service['variants'] as List;

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${index + 1}. ${(service['name']?.toString() ?? 'Service').toUpperCase()}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.3,
              color: context.textColor,
            ),
          ),
          if (variants.isEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 22, top: 4),
              child: Text(
                'No pricing options yet',
                style: context.bodySmall.copyWith(
                  color: context.secondaryTextColor,
                  fontStyle: FontStyle.italic,
                ),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(left: 14, top: 2),
              child: Column(
                children: variants
                    .map(
                      (v) => _buildMenuVariantRow(
                        service,
                        v as Map<String, dynamic>,
                        catColor,
                      ),
                    )
                    .toList(),
              ),
            ),
        ],
      ),
    );
  }

  // VARIANT: checkbox as the bullet, name/details on the left, price right.
  Widget _buildMenuVariantRow(
    Map<String, dynamic> service,
    Map<String, dynamic> variant,
    Color catColor,
  ) {
    final sid = service['id'] as int;
    final vid = variant['id'] as int;
    final key = '${sid}_$vid';
    final isSelected = _selectedBookingItems.containsKey(key);
    final price = variant['price'] as double?;
    final duration = variant['duration'] as int?;
    final gender = variant['gender']?.toString() ?? '';
    final age = variant['age']?.toString() ?? '';
    final ageRange = variant['age_range']?.toString() ?? '';
    final vName = variant['name']?.toString().trim() ?? '';

    final ageText = age.isEmpty
        ? ''
        : (ageRange.isEmpty ? age : '$age ($ageRange)');

    final detailParts = <String>[
      if (gender.isNotEmpty) gender,
      if (ageText.isNotEmpty) ageText,
    ];
    final String title = vName.isNotEmpty
        ? vName
        : (detailParts.isEmpty ? 'Standard' : detailParts.join(' • '));
    final String subtitle = [
      if (vName.isNotEmpty) ...detailParts,
      if (duration != null && duration > 0) _formatMenuDuration(duration),
    ].join(' • ');

    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => _toggleMenuSelection(service, variant),
          borderRadius: BorderRadius.circular(10),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            decoration: BoxDecoration(
              color: isSelected
                  ? context.primaryColor.withValues(alpha: 0.08)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: isSelected
                    ? context.primaryColor.withValues(alpha: 0.5)
                    : context.dividerColor.withValues(alpha: 0.6),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                SizedBox(
                  width: 22,
                  height: 22,
                  child: Checkbox(
                    value: isSelected,
                    onChanged: (_) => _toggleMenuSelection(service, variant),
                    activeColor: context.primaryColor,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: context.textColor,
                        ),
                      ),
                      if (subtitle.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (duration != null && duration > 0) ...[
                              Icon(
                                Icons.timer_outlined,
                                size: 11,
                                color: context.secondaryTextColor,
                              ),
                              const SizedBox(width: 3),
                            ],
                            Flexible(
                              child: Text(
                                subtitle,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  color: context.secondaryTextColor,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                // ✅ dual currency for variant price (right side)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      price != null ? _formatPrice(price) : '—',
                      style: context.bodyMedium.copyWith(
                        fontWeight: FontWeight.w700,
                        color: price != null
                            ? context.primaryColor
                            : context.secondaryTextColor,
                      ),
                    ),
                    if (_showApprox && price != null)
                      Text(
                        '≈ ${_formatUserPrice(price * _exchangeRate!)}',
                        style: context.bodySmall.copyWith(
                          fontStyle: FontStyle.italic,
                          color: context.isDarkMode
                              ? Colors.white60
                              : Colors.grey[600],
                          fontSize: 10,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _ageRangeText(int? minAge, int? maxAge) {
    if (minAge == null || maxAge == null) return '';
    if (maxAge >= 100) return '$minAge+ yrs';
    return '$minAge–$maxAge yrs';
  }

  void _toggleMenuSelection(
    Map<String, dynamic> service,
    Map<String, dynamic> variant,
  ) {
    final sid = service['id'] as int;
    final vid = variant['id'] as int;
    final key = '${sid}_$vid';
    setState(() {
      if (_selectedBookingItems.containsKey(key)) {
        _selectedBookingItems.remove(key);
      } else {
        _selectedBookingItems[key] = {'service_id': sid, 'variant_id': vid};
      }
    });
  }

  // ============================================================
  // REGULAR BOOKING
  // ============================================================
  void _bookSelectedServices() =>
      _openBooking(vip: false, withSelected: true);

  void _bookSelectedServicesVIP() =>
      _openBooking(vip: true, withSelected: true);

  Color _hexToMenuColor(String hex) {
    if (hex.startsWith('#')) {
      try {
        return Color(int.parse('0xFF${hex.substring(1)}'));
      } catch (_) {}
    }
    return const Color(0xFFFF6B8B);
  }

  IconData _menuIconFromName(String? name) {
    final found = _menuIconSuggestions.firstWhere(
      (i) => i['name'] == name,
      orElse: () => _menuIconSuggestions.first,
    );
    return found['icon'] as IconData;
  }

  Future<List<Map<String, dynamic>>> _loadCategoryTree() async {
    try {
      _menuLoadFailed = false;
      final categoriesResponse = await supabase
          .from('salon_categories')
          .select(
            'id, display_name, description, icon_name, color, display_order',
          )
          .eq('salon_id', _salon['id'])
          .eq('is_active', true)
          .order('display_order');

      final servicesResponse = await supabase
          .from('services')
          .select('id, name, description, icon_name, category_id')
          .eq('salon_id', _salon['id'])
          .eq('is_active', true)
          .order('name');

      if (servicesResponse.isEmpty) return [];

      final serviceIds = servicesResponse
          .map<int>((s) => s['id'] as int)
          .toList();

      final variantsResponse = await supabase
          .from('service_variants')
          .select(
            'id, service_id, name, price, duration, salon_gender_id, salon_age_category_id',
          )
          .inFilter('service_id', serviceIds)
          .eq('is_active', true);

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
      for (var v in variantsResponse) {
        final sid = v['service_id'] as int;
        final genderId = v['salon_gender_id'] as int?;
        final ageId = v['salon_age_category_id'] as int?;

        variantsByService.putIfAbsent(sid, () => []).add({
          'id': v['id'],
          'name': v['name']?.toString().trim() ?? '',
          'price': (v['price'] as num?)?.toDouble(),
          'duration': (v['duration'] as num?)?.toInt(),
          'gender': genderId != null ? (genderMap[genderId] ?? '') : '',
          'age': ageId != null ? (ageMap[ageId] ?? '') : '',
          'age_range': ageId != null ? (ageRangeMap[ageId] ?? '') : '',
        });
      }

      final Map<int, List<Map<String, dynamic>>> servicesByCategory = {};
      final List<Map<String, dynamic>> uncategorized = [];
      for (var s in servicesResponse) {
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
      for (var c in categoriesResponse) {
        final cid = c['id'] as int;
        final services = servicesByCategory[cid] ?? [];
        if (services.isEmpty) continue;
        tree.add({
          'id': cid,
          'display_name': c['display_name'] ?? 'Category',
          'description': c['description'] ?? '',
          'icon_name': c['icon_name'],
          'color': c['color'],
          'services': services,
        });
      }
      if (uncategorized.isNotEmpty) {
        tree.add({
          'id': null,
          'display_name': 'Other',
          'description': '',
          'icon_name': null,
          'color': '#9E9E9E',
          'services': uncategorized,
        });
      }
      return tree;
    } catch (e) {
      debugPrint('Error loading category tree: $e');
      _menuLoadFailed = true;
      return [];
    }
  }
}