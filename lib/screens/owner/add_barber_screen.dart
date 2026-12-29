import 'dart:async';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../utils/ip_helper.dart';
import '../../services/timezone_service.dart';
import '../../services/currency_service.dart';
import '../../extensions/context_extensions.dart';

final RouteObserver<ModalRoute<void>> routeObserver =
    RouteObserver<ModalRoute<void>>();

class AddBarberScreen extends StatefulWidget {
  final bool refresh;

  /// Optional: salon to preselect (the dashboards pass ?salonId=)
  final String? salonId;

  const AddBarberScreen({super.key, this.refresh = false, this.salonId});

  @override
  State<AddBarberScreen> createState() => _AddBarberScreenState();
}

class _AddBarberScreenState extends State<AddBarberScreen>
    with RouteAware, AutomaticKeepAliveClientMixin {
  // ==================== CONTROLLERS ====================
  final TextEditingController _searchController = TextEditingController();

  // ==================== SERVICES ====================
  final CurrencyService _currencyService = CurrencyService.instance;

  // ==================== DATA LISTS ====================
  List<Map<String, dynamic>> _searchResults = [];
  List<Map<String, dynamic>> _ownerSalons = [];
  List<Map<String, dynamic>> _services = [];

  // ==================== STAFF ROLE ====================
  // Salons I own (only the owner may give cashier / admin roles).
  // The list above also contains salons where I am an admin (manage_barbers).
  final Set<String> _ownedSalonIds = {};
  // Role check boxes: a person can be a barber, a cashier, an admin or a mix.
  //  * Barber ticked  -> takes appointments (services are required)
  //  * Barber unticked -> desk-only employee (no services, no schedule,
  //    not shown to customers as a barber)
  //  * Admin includes everything Cashier can do.
  bool _isBarber = true;
  // Role of the selected person in the selected salon (null = not added yet)
  String? _existingRole;
  bool? _existingTakes;
  bool _isCashier = false;
  bool _isAdmin = false;

  /// Was Cashier ticked by the user BEFORE Admin was ticked? Admin ticks
  /// Cashier automatically; when Admin is un-ticked again, Cashier goes
  /// back to what the user had chosen (no surprise leftovers).
  bool _cashierBeforeAdmin = false;

  final Map<String, List<int>> _selectedItems = {};

  // ==================== SELECTED ITEMS ====================
  String? _selectedBarberId;
  String? _selectedSalonId;
  Map<String, dynamic>? _selectedSalonDetails;

  // ==================== TIMEZONE VARIABLES ====================
  String _deviceTimezone = '';
  String _salonTimezone = '';
  bool _isTimezoneLoaded = false;

  // ==================== CURRENCY VARIABLES ====================
  String _salonCurrencyCode = 'LKR';

  // ==================== UI STATES ====================
  bool _isLoading = true;
  bool _isSearching = false;
  bool _isLoadingSalons = false;
  bool _isLoadingServices = true;
  bool _isLoadingSalonData = false;

  // Set right before/after showing any dialog on this route so that
  // RouteAware.didPopNext (fired when the dialog route is popped) does not
  // trigger a full data refresh — dialogs are not "returning to this page"
  // navigation events.
  bool _isDialogShowing = false;

  // ==================== IP ADDRESS ====================
  String? _currentIp;
  bool _isLoadingIp = false;

  // ==================== EXPANSION STATE ====================
  final Set<String> _expandedServices = {};
  // Tracks which service ids we've already applied a default expand/collapse
  // state to, so subsequent reloads (e.g. after a dialog closes) don't stomp
  // on the user's manual expand/collapse choices.
  Set<String> _knownServiceIds = {};

  // ==================== CATEGORY TAB STATE ====================
  // null / _kAllTab = the "All" chip (default), otherwise a category name.
  static const String _kAllTab = '__all__';
  String? _selectedCategoryTab;

  // ==================== BARBER ASSIGNED SERVICES ====================
  Set<int> _barberAssignedVariantIds = {};
  Set<String> _barberAssignedServiceIds = {};
  bool _isLoadingBarberServices = false;

  // ==================== TIMERS ====================
  Timer? _debounceTimer;
  bool _isSaving = false; // saving keeps the screen (no full-page loader)
  int _searchSeq = 0; // ignores out-of-date search responses
  String _lastQuery = '';

  // ==================== SUPABASE CLIENT ====================
  final supabase = Supabase.instance.client;

  // ==================== RESPONSIVE HELPERS ====================
  late bool _isWeb;

  // ==================== ✅ CURRENCY HELPERS ====================
  String _formatPrice(dynamic price) {
    return _currencyService.format(
      price: price,
      currencyCode: _salonCurrencyCode,
    );
  }

  // ==================== COMPUTED PROPERTIES ====================
  int get _totalSelectedItems {
    int total = 0;
    _selectedItems.forEach((serviceId, variantList) {
      if (variantList.isEmpty) {
        total += 1;
      } else {
        total += variantList.length;
      }
    });
    return total;
  }

  int get _totalSelectedServices => _selectedItems.keys.length;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _initializeAllData();
    _searchController.addListener(_onSearchChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute) {
      routeObserver.subscribe(this, route);
    }
  }

  @override
  void dispose() {
    routeObserver.unsubscribe(this);
    _debounceTimer?.cancel();
    _searchController.removeListener(_onSearchChanged);
    _searchController.dispose();
    super.dispose();
  }

  @override
  void didPopNext() {
    // A dialog opened on this route (e.g. the "Confirm Add Barber" dialog)
    // also triggers didPopNext when it is dismissed. That is not a real
    // "came back to this screen" navigation, so skip the refresh in that
    // case — otherwise every dialog interaction would reload all data and
    // collapse any expanded service cards.
    if (_isDialogShowing) return;
    _refreshData();
  }

  // ============================================================
  // INITIALIZE ALL DATA
  // ============================================================

  Future<void> _initializeAllData() async {
    try {
      await TimezoneService.initialize();

      final prefs = await SharedPreferences.getInstance();
      // ✅ Use TimezoneService constant
      final cachedTimezone =
          prefs.getString(TimezoneService.kUserTimezone) ??
          prefs.getString('cached_timezone');

      if (cachedTimezone != null && cachedTimezone.isNotEmpty) {
        _deviceTimezone = cachedTimezone;
      } else {
        _deviceTimezone = TimezoneService.getCurrentTimezone();
        await prefs.setString(TimezoneService.kUserTimezone, _deviceTimezone);
        await prefs.setString('cached_timezone', _deviceTimezone);
      }

      if (mounted) {
        setState(() => _isTimezoneLoaded = true);
      }

      await _loadIpAddress();
      await _loadOwnerSalons();
    } catch (e) {
      debugPrint('❌ Error in initialization: $e');
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isLoadingServices = false;
          _isTimezoneLoaded = true;
        });
        _showSnackBar('Something went wrong. Please try again.', Colors.red);
      }
    }
  }

  // ============================================================
  // ✅ LOAD SALON TIMEZONE, HOURS & CURRENCY
  // ============================================================

  Future<void> _loadSalonTimezoneAndHours() async {
    final salonId = _selectedSalonId;
    if (salonId == null) return;

    // the list already has these; used if the query below fails
    String? tz = _selectedSalonDetails?['timezone'] as String?;
    String? currency = _selectedSalonDetails?['currency_code'] as String?;

    try {
      final response = await supabase
          .from('salons')
          .select('timezone, currency_code')
          .eq('id', int.parse(salonId))
          .maybeSingle();
      tz = response?['timezone'] as String? ?? tz;
      currency = response?['currency_code'] as String? ?? currency;
    } catch (e) {
      debugPrint('❌ Error loading business timezone: $e');
    }

    // another business was picked while loading
    if (!mounted || salonId != _selectedSalonId) return;
    setState(() {
      _salonTimezone = (tz != null && tz.isNotEmpty) ? tz : 'Asia/Colombo';
      _salonCurrencyCode = currency ?? 'LKR';
    });
  }

  // ============================================================
  // IP ADDRESS LOADING
  // ============================================================

  Future<void> _loadIpAddress() async {
    if (_isLoadingIp) return;
    if (mounted) setState(() => _isLoadingIp = true);
    try {
      _currentIp = await IpHelper.getPublicIp();
    } catch (e) {
      debugPrint('❌ Error loading IP: $e');
    } finally {
      if (mounted) setState(() => _isLoadingIp = false);
    }
  }

  // ============================================================
  // LOAD DATA METHODS
  // ============================================================

  Future<void> _refreshData() async {
    if (!mounted) return;
    setState(() => _isLoading = true);
    try {
      // _loadOwnerSalons also reloads the selected business's services
      await Future.wait([_loadOwnerSalons(), _loadIpAddress()]);
    } catch (e) {
      debugPrint('❌ Error refreshing data: $e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _loadOwnerSalons() async {
    if (mounted) setState(() => _isLoadingSalons = true);
    try {
      final userId = supabase.auth.currentUser?.id;
      if (userId == null) {
        if (mounted) {
          setState(() {
            _ownerSalons = [];
            _isLoadingSalons = false;
            _isLoading = false;
            _isLoadingServices = false;
          });
        }
        return;
      }

      const salonCols =
          'id, name, address, logo_url, is_active, open_time, close_time, timezone, currency_code';

      final response = await supabase
          .from('salons')
          .select(salonCols)
          .eq('owner_id', userId)
          .eq('is_active', true)
          .order('name');

      final salons = List<Map<String, dynamic>>.from(response);
      final ownedIds = salons.map((s) => s['id'].toString()).toSet();

      // ✅ Salons where I am an admin employee (permission manage_barbers,
      //    which the server only grants while the owner is on Silver+).
      try {
        final access = await supabase.rpc('get_my_staff_access');
        final staffIds = (access as List)
            .map((e) => Map<String, dynamic>.from(e as Map))
            .where(
              (a) =>
                  a['access'] == 'staff' &&
                  ((a['permissions'] as List?) ?? const []).contains(
                    'manage_barbers',
                  ),
            )
            .map((a) => (a['salon_id'] as num).toInt())
            .toList();

        if (staffIds.isNotEmpty) {
          final extra = await supabase
              .from('salons')
              .select(salonCols)
              .inFilter('id', staffIds)
              .eq('is_active', true)
              .order('name');
          salons.addAll(List<Map<String, dynamic>>.from(extra));
        }
      } catch (e) {
        debugPrint('⚠️ Staff salons load failed (non-critical): $e');
      }

      if (!mounted) return;

      setState(() {
        _ownerSalons = salons;
        _ownedSalonIds
          ..clear()
          ..addAll(ownedIds);
        _isLoadingSalons = false;
      });

      // ✅ Load salon data AFTER setState (not inside it)
      if (_ownerSalons.isNotEmpty) {
        // keep the current salon if it is still there, else the one passed
        // in the route (?salonId=), else the first one
        int idx = _ownerSalons.indexWhere(
          (s) => s['id'].toString() == _selectedSalonId,
        );
        if (idx < 0 && widget.salonId != null) {
          idx = _ownerSalons.indexWhere(
            (s) => s['id'].toString() == widget.salonId,
          );
        }
        if (idx < 0) idx = 0;
        _selectedSalonId = _ownerSalons[idx]['id'].toString();
        _selectedSalonDetails = _ownerSalons[idx];
        await _loadSalonTimezoneAndHours();
        if (mounted) await _loadSalonSpecificData();
      } else {
        if (!mounted) return;
        setState(() {
          _isLoading = false;
          _isLoadingServices = false;
        });
      }
    } catch (e) {
      debugPrint('❌ Error loading salons: $e');
      if (!mounted) return;
      setState(() {
        _ownerSalons = [];
        _isLoadingSalons = false;
        _isLoading = false;
        _isLoadingServices = false;
      });
      _showSnackBar(
        'Could not load your businesses. Check your connection.',
        Colors.red,
      );
    }
  }

  // ============================================================
  // LOAD BARBER'S ALREADY-ASSIGNED SERVICES
  // ============================================================

  /// back to the default role for a new person (call inside setState)
  void _resetRole() {
    _existingRole = null;
    _existingTakes = null;
    _isBarber = true;
    _isCashier = false;
    _isAdmin = false;
    _cashierBeforeAdmin = false;
    _isLoadingBarberServices = false;
  }

  /// forget the selected person (call inside setState)
  void _clearSelectedPerson() {
    _selectedBarberId = null;
    _selectedItems.clear();
    _barberAssignedVariantIds = {};
    _barberAssignedServiceIds = {};
    _resetRole();
  }

  Future<void> _loadBarberAssignedServices(String barberId) async {
    final salonId = _selectedSalonId;
    if (salonId == null || !mounted) return;

    // the user may tap another person / business while this is loading
    bool isStale() =>
        !mounted ||
        _selectedBarberId != barberId ||
        _selectedSalonId != salonId;

    setState(() {
      _resetRole();
      _isLoadingBarberServices = true;
    });

    try {
      final salonBarberResponse = await supabase
          .from('salon_barbers')
          .select('id, staff_role, takes_appointments')
          .eq('salon_id', int.parse(salonId))
          .eq('barber_id', barberId)
          .maybeSingle();

      if (isStale()) return;

      if (salonBarberResponse == null) {
        setState(() {
          _barberAssignedVariantIds = {};
          _barberAssignedServiceIds = {};
          _isLoadingBarberServices = false;
        });
        return;
      }

      // Already in this business: show the CURRENT role in the check boxes
      final exRole = (salonBarberResponse['staff_role'] ?? 'barber').toString();
      final exTakes = salonBarberResponse['takes_appointments'] != false;

      final existingServices = await supabase
          .from('barber_services')
          .select('service_id, variant_id')
          .eq('salon_barber_id', salonBarberResponse['id']);

      final Set<int> variantIds = {};
      final Set<String> fullServiceIds = {};

      for (var row in existingServices) {
        if (row['variant_id'] != null) {
          variantIds.add(row['variant_id'] as int);
        } else {
          fullServiceIds.add(row['service_id'].toString());
        }
      }

      if (isStale()) return;
      setState(() {
        _barberAssignedVariantIds = variantIds;
        _barberAssignedServiceIds = fullServiceIds;
        _isLoadingBarberServices = false;
        _existingRole = exRole;
        _existingTakes = exTakes;
        _isBarber = exTakes;
        _isAdmin = exRole == 'admin';
        _isCashier = exRole == 'admin' || exRole == 'cashier';
      });
    } catch (e) {
      debugPrint('❌ Error loading assigned services: $e');
      if (isStale()) return;
      // unknown current role: never treat this person as new (it could
      // overwrite their role), so deselect and let the owner tap again
      setState(_clearSelectedPerson);
      _showSnackBar(
        'Could not load this person. Check your connection and tap again.',
        Colors.orange,
      );
    }
  }

  // ============================================================
  // SEARCH
  // ============================================================

  void _onSearchChanged() {
    final query = _searchController.text.trim();
    if (query == _lastQuery) return; // cursor / focus change only
    _lastQuery = query;
    _searchSeq++;
    _debounceTimer?.cancel();

    if (query.isEmpty) {
      if (mounted) {
        setState(() {
          _searchResults = [];
          _isSearching = false;
          _clearSelectedPerson();
        });
      }
      return;
    }

    if (_selectedSalonId == null) {
      if (mounted) {
        setState(() {
          _searchResults = [];
          _isSearching = false;
        });
        _showSnackBar('Please select a business first', Colors.orange);
      }
      return;
    }

    if (query.length >= 2) {
      if (mounted) setState(() => _isSearching = true);
      _debounceTimer = Timer(const Duration(milliseconds: 500), () {
        if (mounted) _searchUsers(query);
      });
    } else {
      if (mounted) {
        setState(() {
          _searchResults = [];
          _isSearching = false;
        });
      }
    }
  }

  // ============================================================
  // ✅ SEARCH USERS — BATCH CHECK (N+1 → 1 extra query)
  // ============================================================
  Future<void> _searchUsers(String query) async {
    if (query.length < 2) return;
    if (_selectedSalonId == null) {
      if (mounted) {
        setState(() {
          _searchResults = [];
          _isSearching = false;
        });
      }
      return;
    }

    final seq = _searchSeq;
    try {
      if (mounted) setState(() => _isSearching = true);
      final response = await supabase.rpc(
        'get_all_barbers',
        params: {'search_query': query},
      );

      if (!mounted || seq != _searchSeq) return;

      if (response.isEmpty) {
        setState(() {
          _searchResults = [];
          _isSearching = false;
          _clearSelectedPerson();
        });
        return;
      }

      // ✅ Batch check: single query for all barber IDs
      final barberIds = response.map((b) => b['user_id'] as String).toList();

      final existingResponse = await supabase
          .from('salon_barbers')
          .select('barber_id')
          .eq('salon_id', int.parse(_selectedSalonId!))
          .inFilter('barber_id', barberIds);

      final Set<String> alreadyInSalonIds = existingResponse
          .map((r) => r['barber_id'] as String)
          .toSet();

      final List<Map<String, dynamic>> results = [];
      for (var barber in response) {
        results.add({
          'id': barber['user_id'],
          'full_name': barber['full_name'] ?? 'Unknown',
          'email': barber['email'] ?? '',
          'avatar_url': barber['avatar_url'],
          'already_in_salon': alreadyInSalonIds.contains(barber['user_id']),
        });
      }

      // Sort: not-in-salon first, then in-salon
      results.sort((a, b) {
        if (a['already_in_salon'] == b['already_in_salon']) return 0;
        return a['already_in_salon'] ? 1 : -1;
      });

      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _searchResults = results;
        _isSearching = false;
        // never keep a selection that is no longer on screen
        if (!results.any((r) => r['id'] == _selectedBarberId)) {
          _clearSelectedPerson();
        }
      });
    } catch (e) {
      debugPrint('❌ Search error: $e');
      if (!mounted || seq != _searchSeq) return;
      _lastQuery = ''; // allow the same text to be searched again
      setState(() {
        _searchResults = [];
        _isSearching = false;
      });
      _showSnackBar(
        'Could not search. Check your connection and try again.',
        Colors.red,
      );
    }
  }

  // ============================================================
  // LOAD SALON SPECIFIC DATA
  // ============================================================

  Future<void> _loadSalonSpecificData() async {
    if (_selectedSalonId == null) {
      if (mounted) {
        setState(() {
          _isLoadingSalonData = false;
          _isLoadingServices = false;
          _isLoading = false;
        });
      }
      return;
    }
    if (mounted) setState(() => _isLoadingSalonData = true);
    try {
      if (mounted) setState(() => _isLoadingSalonData = false);
      await _loadServicesWithVariants();
      if (!mounted) return;
      setState(() {
        _searchController.clear();
        _searchResults = [];
        _isSearching = false;
        _selectedCategoryTab = null;
        _clearSelectedPerson();
      });
    } catch (e) {
      debugPrint('❌ Error loading salon data: $e');
      if (!mounted) return;
      setState(() {
        _isLoadingSalonData = false;
        _isLoadingServices = false;
        _isLoading = false;
      });
      _showSnackBar(
        'Could not load business data. Check your connection.',
        Colors.red,
      );
    }
  }

  // ============================================================
  // LOAD SERVICES WITH VARIANTS
  // ============================================================

  Future<void> _loadServicesWithVariants() async {
    if (_selectedSalonId == null) {
      if (mounted) {
        setState(() {
          _isLoadingServices = false;
          _isLoading = false;
        });
      }
      return;
    }
    if (mounted) setState(() => _isLoadingServices = true);

    final requestedSalonId = _selectedSalonId!;
    try {
      final salonIdInt = int.parse(requestedSalonId);

      final servicesResponse = await supabase
          .from('services')
          .select('''
            id,
            name,
            description,
            category_id,
            icon_name,
            is_active
          ''')
          .eq('salon_id', salonIdInt)
          .eq('is_active', true)
          .order('name');

      final categoriesResponse = await supabase
          .from('salon_categories')
          .select('id, display_name, description, icon_name, color')
          .eq('salon_id', salonIdInt)
          .eq('is_active', true);

      final Map<int, Map<String, dynamic>> categoryMap = {};
      for (var cat in categoriesResponse) {
        categoryMap[cat['id']] = cat;
      }

      final serviceIds = servicesResponse.map((s) => s['id'] as int).toList();
      List<Map<String, dynamic>> variantsResponse = [];

      if (serviceIds.isNotEmpty) {
        variantsResponse = await supabase
            .from('service_variants')
            .select('''
              id,
              service_id,
              name,
              price,
              duration,
              is_active,
              salon_gender_id,
              salon_age_category_id
            ''')
            .inFilter('service_id', serviceIds)
            .eq('is_active', true);
      }

      final gendersResponse = await supabase
          .from('salon_genders')
          .select('id, display_name')
          .eq('salon_id', salonIdInt)
          .eq('is_active', true);

      final ageCategoriesResponse = await supabase
          .from('salon_age_categories')
          .select('id, display_name, min_age, max_age')
          .eq('salon_id', salonIdInt)
          .eq('is_active', true);

      final Map<int, String> genderMap = {};
      for (var g in gendersResponse) {
        genderMap[g['id']] = g['display_name'];
      }

      final Map<int, Map<String, dynamic>> ageMap = {};
      for (var a in ageCategoriesResponse) {
        ageMap[a['id']] = {
          'display_name': a['display_name'],
          'min_age': a['min_age'],
          'max_age': a['max_age'],
        };
      }

      final Map<int, List<Map<String, dynamic>>> variantsByService = {};
      for (var variant in variantsResponse) {
        final serviceId = variant['service_id'] as int;
        if (!variantsByService.containsKey(serviceId)) {
          variantsByService[serviceId] = [];
        }
        final genderId = variant['salon_gender_id'];
        final ageId = variant['salon_age_category_id'];
        final genderName = genderMap[genderId] ?? 'Unknown';
        final ageData =
            ageMap[ageId] ??
            {'display_name': 'Unknown', 'min_age': 0, 'max_age': 0};
        final ageName =
            '${ageData['display_name']} (${ageData['min_age']}-${ageData['max_age']} yrs)';
        final vName = (variant['name'] ?? '').toString().trim();
        final genderLabel = genderId != null ? genderName : '';
        final ageLabel = ageId != null ? ageName : '';
        final labelParts = <String>[
          if (vName.isNotEmpty) vName,
          if (genderLabel.isNotEmpty) genderLabel,
          if (ageLabel.isNotEmpty) ageLabel,
        ];
        variantsByService[serviceId]!.add({
          'id': variant['id'],
          'name': vName,
          'gender_label': genderLabel,
          'age_label': ageLabel,
          'price': (variant['price'] as num?)?.toDouble() ?? 0.0,
          'duration': variant['duration'] ?? 0,
          'gender_id': genderId,
          'gender_name': genderName,
          'age_category_id': ageId,
          'age_category_name': ageName,
          'display_text': labelParts.isEmpty
              ? 'Standard'
              : labelParts.join(' • '),
        });
      }

      final List<Map<String, dynamic>> processedServices = [];
      for (var service in servicesResponse) {
        final serviceId = service['id'] as int;
        final categoryId = service['category_id'];
        final category =
            categoryMap[categoryId] ??
            {'display_name': 'Other', 'icon_name': 'build', 'color': '#FF6B8B'};
        final variants = variantsByService[serviceId] ?? [];

        variants.sort((a, b) {
          final genderCompare = a['gender_name'].compareTo(b['gender_name']);
          if (genderCompare != 0) return genderCompare;
          return a['age_category_name'].compareTo(b['age_category_name']);
        });

        double minPrice = 0;
        double maxPrice = 0;
        if (variants.isNotEmpty) {
          final prices = variants
              .map<double>((v) => v['price'] as double)
              .toList();
          minPrice = prices.reduce((a, b) => a < b ? a : b);
          maxPrice = prices.reduce((a, b) => a > b ? a : b);
        }

        processedServices.add({
          'id': serviceId.toString(),
          'name': service['name']?.toString() ?? 'Unknown Service',
          'description': service['description']?.toString() ?? '',
          'category_id': categoryId,
          'category_name': category['display_name'],
          'category_description': (category['description'] ?? '').toString(),
          'category_icon_name': (category['icon_name'] ?? 'build').toString(),
          'icon': _getIconFromName(
            service['icon_name']?.toString() ??
                category['icon_name'] ??
                'build',
          ),
          'icon_name':
              service['icon_name']?.toString() ??
              category['icon_name'] ??
              'build',
          'color': category['color'] ?? '#FF6B8B',
          'variants': variants,
          'hasVariants': variants.isNotEmpty,
          'variant_count': variants.length,
          'min_price': minPrice,
          'max_price': maxPrice,
        });
      }

      if (!mounted || requestedSalonId != _selectedSalonId) return;
      setState(() {
        _services = processedServices;
        _isLoadingServices = false;
        _isLoading = false;

        final currentServiceIds = processedServices
            .map((s) => s['id'] as String)
            .toSet();

        _expandedServices.removeWhere((id) => !currentServiceIds.contains(id));

        for (var service in processedServices) {
          final serviceId = service['id'] as String;
          final hasVariants = service['hasVariants'] == true;
          final isNewService = !_knownServiceIds.contains(serviceId);
          if (hasVariants && isNewService) {
            _expandedServices.add(serviceId);
          }
        }

        _knownServiceIds = currentServiceIds;
      });
    } catch (e) {
      debugPrint('❌ Error loading services: $e');
      if (!mounted) return;
      setState(() {
        _isLoadingServices = false;
        _isLoading = false;
        _services = [];
      });
      _showSnackBar(
        'Could not load services. Check your connection.',
        Colors.red,
      );
    }
  }

  IconData _getIconFromName(String iconName) {
    switch (iconName) {
      case 'content_cut':
        return Icons.content_cut;
      case 'face':
        return Icons.face;
      case 'face_retouching_natural':
        return Icons.face_retouching_natural;
      case 'spa':
        return Icons.spa;
      case 'handshake':
        return Icons.handshake;
      case 'build':
        return Icons.build;
      case 'brush':
        return Icons.brush;
      case 'cleaning_services':
        return Icons.cleaning_services;
      case 'massage':
        return Icons.self_improvement;
      case 'health_and_safety':
        return Icons.health_and_safety;
      case 'cut':
        return Icons.cut;
      case 'shower':
        return Icons.shower;
      case 'masks':
        return Icons.masks;
      case 'palette':
        return Icons.palette;
      case 'spa_outlined':
        return Icons.spa_outlined;
      default:
        return Icons.category;
    }
  }

  // ============================================================
  // SELECTION METHODS
  // ============================================================

  void _toggleSelection(String serviceId, [int? variantId]) {
    if (_isSaving || _isLoadingBarberServices) return;
    if (variantId != null && _isVariantAssigned(variantId)) return;
    if (variantId == null && _barberAssignedServiceIds.contains(serviceId)) {
      return;
    }
    setState(() {
      if (variantId == null) {
        if (_selectedItems.containsKey(serviceId)) {
          _selectedItems.remove(serviceId);
        } else {
          _selectedItems[serviceId] = [];
        }
      } else {
        if (!_selectedItems.containsKey(serviceId)) {
          _selectedItems[serviceId] = [];
        }
        if (_selectedItems[serviceId]!.contains(variantId)) {
          _selectedItems[serviceId]!.remove(variantId);
          if (_selectedItems[serviceId]!.isEmpty) {
            _selectedItems.remove(serviceId);
          }
        } else {
          _selectedItems[serviceId]!.add(variantId);
        }
      }
    });
  }

  void _toggleExpand(String serviceId) {
    setState(() {
      if (_expandedServices.contains(serviceId)) {
        _expandedServices.remove(serviceId);
      } else {
        _expandedServices.add(serviceId);
      }
    });
  }

  bool _isSelected(String serviceId, [int? variantId]) {
    if (variantId == null) {
      return _selectedItems.containsKey(serviceId) &&
          _selectedItems[serviceId]!.isEmpty;
    } else {
      return _selectedItems[serviceId]?.contains(variantId) ?? false;
    }
  }

  int _getSelectedCount(String serviceId) {
    return _selectedItems[serviceId]?.length ?? 0;
  }

  bool _isVariantAssigned(int variantId) {
    return _barberAssignedVariantIds.contains(variantId);
  }

  bool _isServiceFullyAssigned(Map<String, dynamic> service) {
    final hasVariants = service['hasVariants'] as bool;
    if (hasVariants) {
      final variants = service['variants'] as List;
      if (variants.isEmpty) return false;
      return variants.every((v) => _barberAssignedVariantIds.contains(v['id']));
    } else {
      return _barberAssignedServiceIds.contains(service['id']);
    }
  }

  Map<String, dynamic>? _findVariantById(String serviceId, int variantId) {
    try {
      for (var s in _services) {
        if (s['id'].toString() == serviceId) {
          for (var v in s['variants']) {
            if (v['id'] == variantId) return v;
          }
        }
      }
      return null;
    } catch (e) {
      debugPrint('❌ Error finding variant: $e');
      return null;
    }
  }

  String _getBarberName() {
    final barber = _searchResults.firstWhere(
      (b) => b['id'] == _selectedBarberId,
      orElse: () => {},
    );
    return barber['full_name'] ?? barber['email'] ?? 'Employee';
  }

  List<Widget> _buildSelectedServicesList() {
    final textColor = context.textColor;
    final secondaryTextColor = context.secondaryTextColor;
    final List<Widget> widgets = [];
    for (var entry in _selectedItems.entries) {
      final serviceId = entry.key;
      final variantIds = entry.value;
      Map<String, dynamic>? service;
      for (var s in _services) {
        if (s['id'].toString() == serviceId) {
          service = s;
          break;
        }
      }
      if (service == null) continue;

      if (variantIds.isEmpty) {
        widgets.add(
          Padding(
            padding: const EdgeInsets.only(left: 8, bottom: 4),
            child: Row(
              children: [
                Icon(Icons.check_circle, size: 16, color: context.successColor),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    service['name'] ?? 'Service',
                    style: TextStyle(
                      fontWeight: FontWeight.w500,
                      color: textColor,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        );
      } else {
        final variantWidgets = <Widget>[];
        for (var variantId in variantIds) {
          final variant = _findVariantById(serviceId, variantId);
          if (variant != null) {
            variantWidgets.add(
              Padding(
                padding: const EdgeInsets.only(left: 24, bottom: 2),
                child: Row(
                  children: [
                    Icon(
                      Icons.check_circle,
                      size: 14,
                      color: context.successColor,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        variant['display_text']?.toString() ?? 'Variant',
                        style: TextStyle(
                          fontSize: 13,
                          color: secondaryTextColor,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }
        }
        if (variantWidgets.isNotEmpty) {
          widgets.add(
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(left: 8, top: 4),
                  child: Text(
                    service['name'] ?? 'Service',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: textColor,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                ...variantWidgets,
              ],
            ),
          );
        }
      }
    }
    return widgets;
  }

  // ============================================================
  // ADD BARBER — single atomic RPC (add_barber_to_salon)
  // ============================================================

  /// Builds [{service_id, variant_id}] from the current selection.
  List<Map<String, dynamic>> _buildServicesPayload() {
    final payload = <Map<String, dynamic>>[];
    for (final entry in _selectedItems.entries) {
      final serviceId = int.parse(entry.key);
      if (entry.value.isEmpty) {
        payload.add({'service_id': serviceId, 'variant_id': null});
      } else {
        for (final variantId in entry.value) {
          payload.add({'service_id': serviceId, 'variant_id': variantId});
        }
      }
    }
    return payload;
  }

  /// Extra info for the activity log (names etc.). The server adds the
  /// trusted fields (salon, counts, timezone) and overrides on clash.
  List<Map<String, dynamic>> _buildSelectedServicesLog() {
    final list = <Map<String, dynamic>>[];
    for (final entry in _selectedItems.entries) {
      final service = _services.firstWhere(
        (s) => s['id'].toString() == entry.key,
        orElse: () => <String, dynamic>{},
      );
      if (service.isEmpty) continue;
      final serviceId = int.parse(entry.key);
      final name = service['name'] ?? 'Unknown';
      if (entry.value.isEmpty) {
        list.add({
          'service_id': serviceId,
          'service_name': name,
          'type': 'full_service',
        });
      } else {
        for (final variantId in entry.value) {
          final variant = _findVariantById(entry.key, variantId);
          list.add({
            'service_id': serviceId,
            'service_name': name,
            'variant_id': variantId,
            'variant_details': variant?['display_text'] ?? 'Variant',
            'type': 'variant',
          });
        }
      }
    }
    return list;
  }

  void _resetAfterAdd() {
    setState(() {
      _clearSelectedPerson();
      _expandedServices
        ..clear()
        ..addAll(
          _services
              .where((s) => s['hasVariants'] == true)
              .map((s) => s['id'] as String),
        );
      _searchController.clear();
      _searchResults = [];
      _isSearching = false;
      _selectedCategoryTab = null;
    });
  }

  Future<void> _addBarber() async {
    // double-tap guard (saving, loading or a dialog already open)
    if (_isLoading || _isSaving || _isDialogShowing) return;
    if (_isLoadingBarberServices) return;

    if (_selectedBarberId == null) {
      _showSnackBar('Please select an employee', context.errorColor);
      return;
    }
    if (_selectedSalonId == null) {
      _showSnackBar('Please select a business', context.errorColor);
      return;
    }
    if (_takesAppointments &&
        _createsSchedule &&
        _totalSelectedItems == 0 &&
        !_hasKeptServices) {
      _showSnackBar('Please select at least one service', context.errorColor);
      return;
    }

    final confirmed = await _showConfirmAddBarberDialog();
    if (!confirmed || !mounted) return;

    await _submitAddBarber();
  }

  /// null = could not check
  Future<int?> _countUpcomingAppointments() async {
    try {
      final today = DateTime.now().toIso8601String().substring(0, 10);
      final rows = await supabase
          .from('appointments')
          .select('id')
          .eq('salon_id', int.parse(_selectedSalonId!))
          .eq('barber_id', _selectedBarberId!)
          .gte('appointment_date', today)
          .inFilter('status', ['pending', 'confirmed', 'in_progress']);
      return (rows as List).length;
    } catch (e) {
      debugPrint('❌ Error counting appointments: $e');
      return null;
    }
  }

  Future<bool?> _confirmDeskOnly(int upcoming) async {
    _isDialogShowing = true; // closing it must not refresh the screen
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        backgroundColor: dialogContext.cardColor,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          'Stop taking new bookings?',
          style: TextStyle(
            color: dialogContext.textColor,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: Text(
          'This person has $upcoming upcoming appointment(s).\n\n'
          '• Customers will no longer see them in the employee list (no new bookings)\n'
          '• The existing $upcoming appointment(s) stay with them and must be finished, moved or cancelled as usual',
          style: TextStyle(color: dialogContext.secondaryTextColor),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
    _isDialogShowing = false;
    return ok;
  }

  Future<void> _submitAddBarber() async {
    setState(() => _isSaving = true);

    try {
      final barberName = _getBarberName();

      // Existing member whose role changed (not desk-only -> barber, that goes
      // through add_barber_to_salon because it needs services + schedule)
      final bool viaSetRole =
          _roleChangedForExisting &&
          !(_existingTakes == false && _takesAppointments);
      if (viaSetRole) {
        // barber -> desk-only with upcoming appointments: warn, don't block
        if (_existingTakes == true && !_takesAppointments) {
          final upcoming = await _countUpcomingAppointments();
          if (upcoming == null) {
            _showSnackBar(
              'Could not check upcoming appointments. Please try again.',
              Colors.orange,
            );
            return;
          }
          if (upcoming > 0) {
            if (!mounted) return;
            final ok = await _confirmDeskOnly(upcoming);
            if (ok != true) {
              if (mounted) setState(() => _isSaving = false);
              return;
            }
          }
        }
        final roleRes = await supabase.rpc(
          'set_staff_role',
          params: {
            'p_salon_id': int.parse(_selectedSalonId!),
            'p_barber_id': _selectedBarberId!,
            'p_staff_role': _staffRole,
            'p_takes_appointments': _takesAppointments,
          },
        );
        final rr = Map<String, dynamic>.from(roleRes as Map);
        if (!mounted) return;
        if (rr['success'] != true) {
          _showSnackBar(
            rr['message']?.toString() ?? 'Could not change the role',
            context.errorColor,
          );
          return;
        }
        // role only (no services to add) -> done
        if (!_takesAppointments || _totalSelectedItems == 0) {
          _showSnackBar('Role updated: $_roleSummary', context.successColor);
          _resetAfterAdd();
          return;
        }
      }

      final result = await supabase.rpc(
        'add_barber_to_salon',
        params: {
          'p_salon_id': int.parse(_selectedSalonId!),
          'p_barber_id': _selectedBarberId!,
          'p_services': _takesAppointments ? _buildServicesPayload() : [],
          'p_meta': {
            'barber_name': barberName,
            'device_timezone': _deviceTimezone,
            'selected_services_count': _takesAppointments
                ? _totalSelectedItems
                : 0,
            'selected_services': _takesAppointments
                ? _buildSelectedServicesLog()
                : [],
          },
          'p_ip': _currentIp,
          'p_takes_appointments': _takesAppointments,
          'p_staff_role': _canSetStaffRole ? _staffRole : 'barber',
        },
      );

      if (!mounted) return;

      final res = Map<String, dynamic>.from(result as Map);
      if (res['success'] != true) {
        final inactive = res['code'] == 'barber_inactive';
        _showSnackBar(
          res['message']?.toString() ?? 'Failed to add employee',
          inactive ? Colors.orange : context.errorColor,
        );
        return;
      }

      final services = res['services_added'] ?? 0;
      final variants = res['variants_added'] ?? 0;

      final title = _isExistingMember
          ? 'Saved!'
          : (_takesAppointments ? 'Employee added!' : 'Staff added!');
      final detail = _takesAppointments && _createsSchedule
          ? ' • $services services, $variants variants'
          : '';
      final role = _canSetStaffRole ? ' • $_roleSummary' : '';

      _showSnackBar('$title$detail$role', context.successColor);

      _resetAfterAdd();
    } on PostgrestException catch (e) {
      debugPrint('❌ Error adding barber (postgrest): ${e.message}');
      if (mounted) _showSnackBar(e.message, context.errorColor);
    } catch (e) {
      debugPrint('❌ Error adding barber: $e');
      if (mounted) {
        _showSnackBar('Could not save. Please try again.', context.errorColor);
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<bool> _showConfirmAddBarberDialog() async {
    final primaryColor = context.primaryColor;
    final textColor = context.textColor;
    final secondaryTextColor = context.secondaryTextColor;

    _isDialogShowing = true;
    bool? confirm;
    try {
      confirm = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) {
          final screenHeight = MediaQuery.of(dialogContext).size.height;
          final maxDialogHeight = screenHeight * 0.85;

          return Dialog(
            backgroundColor: context.backgroundColor,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 24,
              vertical: 24,
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: maxDialogHeight,
                maxWidth: _isWeb ? 450 : 420,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // ✅ Scroll වෙන content (header + body)
                  Flexible(
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // ===== HEADER =====
                          Padding(
                            padding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
                            child: Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.all(8),
                                  decoration: BoxDecoration(
                                    color: primaryColor,
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Icon(
                                    Icons.person_add,
                                    color: Colors.white,
                                    size: 24,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Text(
                                    _isExistingMember
                                        ? 'Confirm Changes'
                                        : 'Confirm Add Employee',
                                    style: TextStyle(
                                      fontSize: 20,
                                      fontWeight: FontWeight.bold,
                                      color: textColor,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          // ===== BODY =====
                          Padding(
                            padding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: primaryColor.withValues(alpha: 0.05),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(
                                        Icons.person,
                                        color: primaryColor,
                                        size: 20,
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Text(
                                          '${_isExistingMember ? 'Update' : 'Add'} ${_getBarberName()} ${_isExistingMember ? 'in' : 'to'} ${_selectedSalonDetails?['name'] ?? 'business'}?',
                                          style: TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w500,
                                            color: textColor,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 16),
                                if (_createsSchedule) ...[
                                  _buildInfoBox(
                                    icon: Icons.schedule,
                                    color: Colors.green,
                                    title: 'Auto Schedule',
                                    subtitle:
                                        'All days (Mon-Sun) will be set as working days with business hours',
                                  ),
                                  const SizedBox(height: 12),
                                  _buildInfoBox(
                                    icon: Icons.restaurant,
                                    color: Colors.orange,
                                    title: 'Lunch Break',
                                    subtitle:
                                        'Loaded from: Special → Regular → Default (12-1 PM)',
                                  ),
                                  const SizedBox(height: 12),
                                  _buildInfoBox(
                                    icon: Icons.access_time,
                                    color: Colors.blue,
                                    title: 'Timezone',
                                    subtitle:
                                        'Business hours saved in UTC. Business: ${_salonTimezone.split('/').last}',
                                  ),
                                ],
                                if (_canSetStaffRole &&
                                    (_isCashier || _isAdmin || !_isBarber)) ...[
                                  if (_createsSchedule)
                                    const SizedBox(height: 12),
                                  _buildInfoBox(
                                    icon: Icons.badge_outlined,
                                    color: Colors.purple,
                                    title: _roleSummary,
                                    subtitle: _roleDescription,
                                  ),
                                ],
                                if (_takesAppointments &&
                                    _totalSelectedItems > 0) ...[
                                  const SizedBox(height: 20),
                                  Text(
                                    'Selected Services:',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 16,
                                      color: textColor,
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                  // ✅ Limit to 10 items + "+N more"
                                  Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      ..._buildSelectedServicesList().take(10),
                                      if (_buildSelectedServicesList().length >
                                          10)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            left: 8,
                                            top: 4,
                                          ),
                                          child: Text(
                                            '+${_buildSelectedServicesList().length - 10} more services',
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontStyle: FontStyle.italic,
                                              color: secondaryTextColor,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ],
                                const SizedBox(height: 16),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  // ✅ FIXED BUTTONS — scroll එකෙන් එළියේ
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextButton(
                            onPressed: () =>
                                Navigator.pop(dialogContext, false),
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                            ),
                            child: Text(
                              'Cancel',
                              style: TextStyle(
                                fontSize: 14,
                                color: secondaryTextColor,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: ElevatedButton(
                            onPressed: () => Navigator.pop(dialogContext, true),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: primaryColor,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            child: Text(
                              _isExistingMember ? 'Confirm' : 'Confirm Add',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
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
        },
      );
    } finally {
      _isDialogShowing = false;
    }
    return confirm == true;
  }

  void _showSnackBar(String message, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: color,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        duration: const Duration(seconds: 4),
      ),
    );
  }

  // ============================================================
  // UI BUILDERS
  // ============================================================

  Widget _buildInfoBox({
    required IconData icon,
    required Color color,
    required String title,
    required String subtitle,
  }) {
    final textColor = context.textColor;
    final secondaryTextColor = context.secondaryTextColor;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                    color: textColor,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  subtitle,
                  style: TextStyle(fontSize: 11, color: secondaryTextColor),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCategoryChip(String label, bool isSelected, VoidCallback onTap) {
    final primaryColor = context.primaryColor;
    final textColor = context.textColor;
    final cardColor = context.cardColor;
    final isDark = context.isDarkMode;

    return FilterChip(
      label: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 160),
        child: Text(
          label,
          style: TextStyle(
            color: isSelected ? primaryColor : textColor,
            fontWeight: isSelected ? FontWeight.w600 : FontWeight.normal,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      selected: isSelected,
      onSelected: (_) => onTap(),
      selectedColor: primaryColor.withValues(alpha: 0.2),
      checkmarkColor: primaryColor,
      backgroundColor: isDark ? cardColor : Colors.grey[100],
      shape: StadiumBorder(
        side: BorderSide(
          color: isSelected ? primaryColor : Colors.transparent,
          width: 1,
        ),
      ),
    );
  }

  static const List<String> _serifFallback = [
    'Georgia',
    'Times New Roman',
    'serif',
  ];

  Color _hexToCategoryColor(String? hex) {
    if (hex != null && hex.startsWith('#') && hex.length >= 7) {
      try {
        return Color(int.parse('0xFF${hex.substring(1, 7)}'));
      } catch (_) {}
    }
    return context.primaryColor;
  }

  /// 45 -> "45 min", 60 -> "1 hr", 90 -> "1 hr 30 min", 120 -> "2 hrs".
  String _formatDuration(int minutes) {
    final h = minutes ~/ 60;
    final m = minutes % 60;
    if (h == 0) return '$m min';
    final hText = h == 1 ? '1 hr' : '$h hrs';
    return m == 0 ? hText : '$hText $m min';
  }

  // CATEGORY: tinted section, centered serif italic heading, small
  // description under the name, underline (only categories get a line).
  Widget _buildCategorySection(
    String catName,
    List<Map<String, dynamic>> services,
  ) {
    final isDark = context.isDarkMode;
    final secondaryTextColor = context.secondaryTextColor;
    final first = services.first;
    final color = _hexToCategoryColor(first['color']?.toString());
    final icon = _getIconFromName(
      first['category_icon_name']?.toString() ?? 'build',
    );
    final desc = (first['category_description'] ?? '').toString().trim();

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.10 : 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.22)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 19, color: color),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  catName,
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
                    color: secondaryTextColor,
                  ),
                ),
              ),
            ),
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
            _buildServiceCard(services[i], i),
        ],
      ),
    );
  }

  // SERVICE: numbered, UPPERCASE bold, starts at the far left, no line.
  // Its options (variants) start further to the right.
  Widget _buildServiceCard(Map<String, dynamic> service, int index) {
    final primaryColor = context.primaryColor;
    final textColor = context.textColor;
    final secondaryTextColor = context.secondaryTextColor;

    final serviceId = service['id'] as String;
    final hasVariants = service['hasVariants'] as bool;
    final variants = service['variants'] as List;
    final selectedCount = _getSelectedCount(serviceId);
    final isExpanded = _expandedServices.contains(serviceId);
    final isFullyAssigned =
        _selectedBarberId != null && _isServiceFullyAssigned(service);
    final description = (service['description'] ?? '').toString().trim();
    final totalSelected = hasVariants
        ? selectedCount
        : (_isSelected(serviceId) ? 1 : 0);

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: hasVariants ? () => _toggleExpand(serviceId) : null,
            borderRadius: BorderRadius.circular(8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${index + 1}. ${(service['name'] ?? 'Service').toString().toUpperCase()}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.3,
                          color: textColor,
                        ),
                      ),
                      if (description.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            description,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontStyle: FontStyle.italic,
                              color: secondaryTextColor,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (isFullyAssigned)
                  Container(
                    margin: const EdgeInsets.only(left: 6),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.blueGrey.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: const Text(
                      'Already Assigned',
                      style: TextStyle(
                        fontSize: 10,
                        color: Colors.blueGrey,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                if (totalSelected > 0)
                  Container(
                    margin: const EdgeInsets.only(left: 6),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: primaryColor,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      '$totalSelected',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 11,
                      ),
                    ),
                  ),
                if (hasVariants)
                  AnimatedRotation(
                    duration: const Duration(milliseconds: 300),
                    turns: isExpanded ? 0.5 : 0.0,
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        Icons.keyboard_arrow_down,
                        color: secondaryTextColor,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 22, top: 2),
            child: hasVariants
                ? (isExpanded
                      ? Column(
                          children: variants
                              .map<Widget>(
                                (variant) => _buildVariantCard(
                                  serviceId,
                                  Map<String, dynamic>.from(variant as Map),
                                ),
                              )
                              .toList(),
                        )
                      : (selectedCount > 0
                            ? Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.check_circle,
                                      size: 14,
                                      color: context.successColor,
                                    ),
                                    const SizedBox(width: 8),
                                    Flexible(
                                      child: Text(
                                        '$selectedCount option${selectedCount > 1 ? 's' : ''} selected',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w500,
                                          color: context.successColor,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                              )
                            : const SizedBox.shrink()))
                : _buildWholeServiceRow(serviceId),
          ),
        ],
      ),
    );
  }

  // Service without options: one selectable row for the whole service.
  Widget _buildWholeServiceRow(String serviceId) {
    final isDark = context.isDarkMode;
    final primaryColor = context.primaryColor;
    final textColor = context.textColor;
    final secondaryTextColor = context.secondaryTextColor;
    final dividerColor = context.dividerColor;

    final isAssigned =
        _selectedBarberId != null &&
        _barberAssignedServiceIds.contains(serviceId);
    final isSelected = _isSelected(serviceId);

    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Opacity(
        opacity: isAssigned ? 0.55 : 1.0,
        child: InkWell(
          onTap: isAssigned ? null : () => _toggleSelection(serviceId),
          borderRadius: BorderRadius.circular(10),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            decoration: BoxDecoration(
              color: isAssigned
                  ? (isDark ? Colors.grey[850] : Colors.grey[200])
                  : (isSelected
                        ? primaryColor.withValues(alpha: 0.08)
                        : Colors.transparent),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: (isSelected && !isAssigned)
                    ? primaryColor.withValues(alpha: 0.5)
                    : dividerColor.withValues(alpha: 0.7),
              ),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: 22,
                  height: 22,
                  child: isAssigned
                      ? Icon(Icons.lock, size: 18, color: secondaryTextColor)
                      : Checkbox(
                          value: isSelected,
                          onChanged: (_) => _toggleSelection(serviceId),
                          activeColor: primaryColor,
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                        ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    isAssigned ? 'Already Assigned' : 'Select this service',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: isAssigned ? secondaryTextColor : textColor,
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

  // VARIANT: checkbox as the bullet, name/details on the left, price right.
  Widget _buildVariantCard(String serviceId, Map<String, dynamic> variant) {
    final isDark = context.isDarkMode;
    final primaryColor = context.primaryColor;
    final textColor = context.textColor;
    final secondaryTextColor = context.secondaryTextColor;
    final dividerColor = context.dividerColor;

    final isSelected = _isSelected(serviceId, variant['id']);
    final isAssigned = _isVariantAssigned(variant['id'] as int);

    final vName = (variant['name'] ?? '').toString().trim();
    final gender = (variant['gender_label'] ?? '').toString();
    final age = (variant['age_label'] ?? '').toString();
    final detailParts = <String>[
      if (gender.isNotEmpty) gender,
      if (age.isNotEmpty) age,
    ];
    final title = vName.isNotEmpty
        ? vName
        : (detailParts.isEmpty ? 'Standard' : detailParts.join(' • '));
    final duration = (variant['duration'] as num?)?.toInt() ?? 0;
    final subtitle = [
      if (vName.isNotEmpty) ...detailParts,
      if (duration > 0) _formatDuration(duration),
    ].join(' • ');

    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Opacity(
        opacity: isAssigned ? 0.55 : 1.0,
        child: InkWell(
          onTap: isAssigned
              ? null
              : () => _toggleSelection(serviceId, variant['id']),
          borderRadius: BorderRadius.circular(10),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            decoration: BoxDecoration(
              color: isAssigned
                  ? (isDark ? Colors.grey[850] : Colors.grey[200])
                  : (isSelected
                        ? primaryColor.withValues(alpha: 0.08)
                        : Colors.transparent),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: (isSelected && !isAssigned)
                    ? primaryColor.withValues(alpha: 0.5)
                    : dividerColor.withValues(alpha: 0.7),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                SizedBox(
                  width: 22,
                  height: 22,
                  child: isAssigned
                      ? Icon(Icons.lock, size: 18, color: secondaryTextColor)
                      : Checkbox(
                          value: isSelected,
                          onChanged: (_) =>
                              _toggleSelection(serviceId, variant['id']),
                          activeColor: primaryColor,
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                        ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 6,
                        runSpacing: 2,
                        children: [
                          Text(
                            title,
                            style: TextStyle(
                              fontWeight: FontWeight.w500,
                              fontSize: 12.5,
                              color: (isSelected && !isAssigned)
                                  ? primaryColor
                                  : textColor,
                            ),
                          ),
                          if (isAssigned)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.blueGrey.withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: const Text(
                                'Already Assigned',
                                style: TextStyle(
                                  fontSize: 9,
                                  color: Colors.blueGrey,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                        ],
                      ),
                      if (subtitle.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (duration > 0) ...[
                              Icon(
                                Icons.timer_outlined,
                                size: 11,
                                color: secondaryTextColor,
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
                                  color: secondaryTextColor,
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
                // Price on the right, like the price list
                Text(
                  _formatPrice(variant['price']),
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: isAssigned ? secondaryTextColor : primaryColor,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildServicesSection() {
    final isDark = context.isDarkMode;
    final primaryColor = context.primaryColor;
    final textColor = context.textColor;
    final secondaryTextColor = context.secondaryTextColor;
    final cardColor = context.cardColor;

    if (_services.isEmpty && !_isLoadingServices) {
      return Card(
        elevation: _isWeb ? 4 : 2,
        color: cardColor,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: Container(
          padding: const EdgeInsets.all(40),
          child: Column(
            children: [
              Icon(
                Icons.build_circle_outlined,
                size: 64,
                color: isDark ? Colors.white30 : Colors.grey[400],
              ),
              const SizedBox(height: 16),
              Text(
                'No services available',
                style: TextStyle(
                  fontSize: _isWeb ? 18 : 16,
                  color: secondaryTextColor,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Please add services to this business first',
                style: TextStyle(
                  fontSize: _isWeb ? 14 : 12,
                  color: secondaryTextColor,
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (_services.isEmpty && _isLoadingServices) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            children: [
              CircularProgressIndicator(color: primaryColor),
              const SizedBox(height: 16),
              Text('Loading services...', style: TextStyle(color: textColor)),
            ],
          ),
        ),
      );
    }

    final Map<String, List<Map<String, dynamic>>> groupedServices = {};
    for (var service in _services) {
      final category = service['category_name'] as String;
      if (!groupedServices.containsKey(category)) {
        groupedServices[category] = [];
      }
      groupedServices[category]!.add(service);
    }

    final List<String> categories = groupedServices.keys.toList();
    // Default (and fallback) is "All": nothing chosen yet, or the chosen
    // category no longer exists -> show every category.
    final bool showAll =
        _selectedCategoryTab == null ||
        _selectedCategoryTab == _kAllTab ||
        !groupedServices.containsKey(_selectedCategoryTab);

    // One section per category ("All" = every category)
    final List<MapEntry<String, List<Map<String, dynamic>>>> sectionsToShow =
        showAll
        ? groupedServices.entries.toList()
        : [
            if (groupedServices[_selectedCategoryTab] != null &&
                groupedServices[_selectedCategoryTab]!.isNotEmpty)
              MapEntry(
                _selectedCategoryTab!,
                groupedServices[_selectedCategoryTab]!,
              ),
          ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          margin: const EdgeInsets.only(bottom: 16),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: primaryColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  Icons.build_circle_outlined,
                  color: primaryColor,
                  size: 24,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Select Services',
                  style: TextStyle(
                    fontSize: _isWeb ? 22 : 18,
                    fontWeight: FontWeight.bold,
                    color: textColor,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (_totalSelectedServices > 0)
                Container(
                  margin: const EdgeInsets.only(left: 8),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: primaryColor.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    '$_totalSelectedServices service${_totalSelectedServices > 1 ? 's' : ''} selected',
                    style: TextStyle(
                      fontSize: _isWeb ? 14 : 12,
                      fontWeight: FontWeight.w600,
                      color: primaryColor,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
          ),
        ),
        Container(
          margin: const EdgeInsets.only(bottom: 16),
          height: 45,
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: [
              _buildCategoryChip('All', showAll, () {
                setState(() => _selectedCategoryTab = _kAllTab);
              }),
              const SizedBox(width: 8),
              ...categories.map(
                (category) => Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: _buildCategoryChip(
                    category,
                    _selectedCategoryTab == category,
                    () => setState(() => _selectedCategoryTab = category),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (_isWeb)
          Wrap(
            spacing: 16,
            runSpacing: 0,
            crossAxisAlignment: WrapCrossAlignment.start,
            children: [
              for (final entry in sectionsToShow)
                SizedBox(
                  width: 420,
                  child: _buildCategorySection(entry.key, entry.value),
                ),
            ],
          )
        else
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final entry in sectionsToShow)
                _buildCategorySection(entry.key, entry.value),
            ],
          ),
      ],
    );
  }

  Widget _buildSalonSection() {
    final isWeb = context.isWeb;
    final isDark = context.isDarkMode;
    final primaryColor = context.primaryColor;
    final textColor = context.textColor;
    final cardColor = context.cardColor;

    return Card(
      elevation: isWeb ? 4 : 2,
      color: cardColor,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: EdgeInsets.all(isWeb ? 20 : 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: primaryColor.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(Icons.store, color: primaryColor, size: 24),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Select Business',
                    style: TextStyle(
                      fontSize: isWeb ? 20 : 18,
                      fontWeight: FontWeight.bold,
                      color: textColor,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (_ownerSalons.isEmpty && !_isLoadingSalons)
              _buildNoSalonWarning()
            else if (_ownerSalons.isEmpty && _isLoadingSalons)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Column(
                    children: [
                      CircularProgressIndicator(
                        color: isDark ? primaryColor : primaryColor,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Loading businesses...',
                        style: TextStyle(color: textColor),
                      ),
                    ],
                  ),
                ),
              )
            else
              ListView.separated(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: _ownerSalons.length,
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (context, index) {
                  final salon = _ownerSalons[index];
                  final isSelected = _selectedSalonId == salon['id'].toString();
                  return _buildSalonTile(salon, isSelected);
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildNoSalonWarning() {
    final isDark = context.isDarkMode;
    final textColor = context.textColor;
    final secondaryTextColor = context.secondaryTextColor;
    final primaryColor = context.primaryColor;
    final cardColor = context.cardColor;

    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isDark
              ? Colors.orange.withValues(alpha: 0.4)
              : Colors.orange[200]!,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.warning_amber_rounded,
            size: 48,
            color: isDark ? Colors.orange[300] : Colors.orange[700],
          ),
          const SizedBox(height: 12),
          Text(
            'No Businesses Found',
            style: TextStyle(
              fontSize: _isWeb ? 18 : 16,
              color: textColor,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'You need to create a business first before adding employees.',
            style: TextStyle(
              fontSize: _isWeb ? 14 : 12,
              color: secondaryTextColor,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 16),
          ElevatedButton.icon(
            onPressed: () => context.push('/owner/salon/create'),
            icon: const Icon(Icons.add_business),
            label: const Text('Create Business'),
            style: ElevatedButton.styleFrom(
              backgroundColor: primaryColor,
              foregroundColor: Colors.white,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSalonTile(Map<String, dynamic> salon, bool isSelected) {
    final isDark = context.isDarkMode;
    final primaryColor = context.primaryColor;
    final textColor = context.textColor;
    final secondaryTextColor = context.secondaryTextColor;
    final cardColor = context.cardColor;
    final borderColor = context.dividerColor;

    return InkWell(
      onTap: () async {
        if (_selectedSalonId == salon['id'].toString()) return;

        if (mounted) {
          setState(() {
            _selectedSalonId = salon['id'].toString();
            _selectedSalonDetails = salon;
            _clearSelectedPerson();
            _searchController.clear();
            _searchResults = [];
            _isSearching = false;
            _selectedCategoryTab = null;
            _barberAssignedVariantIds = {};
            _barberAssignedServiceIds = {};
            _expandedServices.clear();
            _knownServiceIds = {};
            _services = [];
            _isLoadingServices = true;
          });
        }
        await _loadSalonTimezoneAndHours();
        if (mounted) await _loadSalonSpecificData();
      },
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: isSelected ? primaryColor.withValues(alpha: 0.05) : cardColor,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected ? primaryColor : borderColor,
            width: isSelected ? 2 : 1,
          ),
        ),
        // very narrow tile: drop the avatar and tick so the Row cannot
        // overflow (the border still shows which one is selected)
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact = constraints.maxWidth < 140;
            return Row(
          children: [
            if (!compact) ...[
            CircleAvatar(
              radius: 20,
              backgroundColor: isSelected
                  ? primaryColor
                  : (isDark ? Colors.grey[800] : Colors.grey[100]),
              backgroundImage: salon['logo_url'] != null
                  ? NetworkImage(salon['logo_url'])
                  : null,
              child: salon['logo_url'] == null
                  ? Icon(
                      Icons.store,
                      color: isSelected ? Colors.white : secondaryTextColor,
                      size: 20,
                    )
                  : null,
            ),
            const SizedBox(width: 12),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    salon['name'] ?? 'Unnamed Business',
                    style: TextStyle(
                      fontWeight: isSelected
                          ? FontWeight.bold
                          : FontWeight.w500,
                      fontSize: 15,
                      color: textColor,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (salon['address'] != null)
                    Text(
                      salon['address'],
                      style: TextStyle(fontSize: 12, color: secondaryTextColor),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
            if (isSelected && !compact) ...[
              const SizedBox(width: 8),
              Icon(Icons.check_circle, color: primaryColor, size: 24),
            ],
          ],
        );
          },
        ),
      ),
    );
  }

  Widget _buildSearchSection() {
    final isWeb = context.isWeb;
    final isDark = context.isDarkMode;
    final primaryColor = context.primaryColor;
    final textColor = context.textColor;
    final secondaryTextColor = context.secondaryTextColor;
    final cardColor = context.cardColor;
    final dividerColor = context.dividerColor;

    return Card(
      elevation: isWeb ? 4 : 2,
      color: cardColor,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: EdgeInsets.all(isWeb ? 20 : 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: primaryColor.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(Icons.search, color: primaryColor, size: 24),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Search Employees',
                    style: TextStyle(
                      fontSize: isWeb ? 20 : 18,
                      fontWeight: FontWeight.bold,
                      color: textColor,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _searchController,
              enabled: _selectedSalonId != null,
              style: TextStyle(color: textColor),
              decoration: InputDecoration(
                hintText: _selectedSalonId != null
                    ? 'Type name or email to search...'
                    : 'Select a business first',
                prefixIcon: Icon(Icons.search, color: secondaryTextColor),
                suffixIcon: _searchController.text.isNotEmpty
                    ? IconButton(
                        icon: Icon(Icons.clear, color: secondaryTextColor),
                        onPressed: () {
                          _searchController.clear();
                          setState(() {
                            _searchResults = [];
                            _isSearching = false;
                            _clearSelectedPerson();
                            _barberAssignedVariantIds = {};
                            _barberAssignedServiceIds = {};
                          });
                        },
                      )
                    : null,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: primaryColor, width: 2),
                ),
                contentPadding: EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: isWeb ? 16 : 12,
                ),
                filled: true,
                fillColor: isDark ? const Color(0xFF2A2A2A) : Colors.grey[50],
              ),
            ),
            if (_selectedSalonId == null)
              Padding(
                padding: const EdgeInsets.only(left: 12, top: 8),
                child: Text(
                  '⚠️ Please select a business first to search employees',
                  style: TextStyle(
                    fontSize: isWeb ? 13 : 12,
                    color: Colors.orange[700],
                    fontStyle: FontStyle.italic,
                  ),
                ),
              ),
            if (_searchController.text.isNotEmpty &&
                _searchController.text.length < 2)
              Padding(
                padding: const EdgeInsets.only(left: 12, top: 8),
                child: Text(
                  '🔍 Type at least 2 characters to search',
                  style: TextStyle(
                    fontSize: isWeb ? 13 : 12,
                    color: secondaryTextColor,
                    fontStyle: FontStyle.italic,
                  ),
                ),
              ),
            if (_isSearching) ...[
              const SizedBox(height: 16),
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Column(
                    children: [
                      CircularProgressIndicator(color: primaryColor),
                      const SizedBox(height: 12),
                      Text(
                        'Searching for employees...',
                        style: TextStyle(color: textColor),
                      ),
                    ],
                  ),
                ),
              ),
            ] else if (_searchResults.isNotEmpty) ...[
              const SizedBox(height: 16),
              ListView.separated(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: _searchResults.length,
                separatorBuilder: (_, _) =>
                    Divider(color: dividerColor, height: 1),
                itemBuilder: (context, index) {
                  final barber = _searchResults[index];
                  final isSelected = _selectedBarberId == barber['id'];
                  return _buildBarberTile(barber, isSelected);
                },
              ),
            ] else if (_searchController.text.isNotEmpty &&
                _searchController.text.length >= 2 &&
                !_isSearching) ...[
              const SizedBox(height: 16),
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Column(
                    children: [
                      Icon(
                        Icons.person_search,
                        size: 48,
                        color: isDark ? Colors.white30 : Colors.grey[400],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'No employees found',
                        style: TextStyle(
                          fontSize: isWeb ? 16 : 14,
                          color: secondaryTextColor,
                        ),
                      ),
                      Text(
                        'Try a different name or email',
                        style: TextStyle(
                          fontSize: isWeb ? 12 : 11,
                          color: secondaryTextColor,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildBarberTile(Map<String, dynamic> barber, bool isSelected) {
    final isWeb = context.isWeb;
    final isDark = context.isDarkMode;
    final primaryColor = context.primaryColor;
    final textColor = context.textColor;
    final secondaryTextColor = context.secondaryTextColor;

    final alreadyInSalon = barber['already_in_salon'] == true;

    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      leading: CircleAvatar(
        radius: 24,
        backgroundColor: isSelected
            ? primaryColor
            : (isDark ? Colors.grey[800] : Colors.grey[200]),
        backgroundImage: barber['avatar_url'] != null
            ? NetworkImage(barber['avatar_url'])
            : null,
        child: barber['avatar_url'] == null
            ? Text(
                (barber['full_name'] ?? '').toString().trim().isEmpty
                    ? '?'
                    : barber['full_name'].toString().trim()[0].toUpperCase(),
                style: TextStyle(
                  color: isSelected ? Colors.white : secondaryTextColor,
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
              )
            : null,
      ),
      title: Text(
        barber['full_name'] ?? 'Unknown',
        style: TextStyle(
          fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
          fontSize: isWeb ? 16 : 14,
          color: textColor,
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            barber['email'] ?? '',
            style: TextStyle(
              fontSize: isWeb ? 14 : 12,
              color: secondaryTextColor,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          if (alreadyInSalon)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.blue.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.blue, width: 0.5),
                ),
                child: const Text(
                  'Already in this business',
                  style: TextStyle(
                    fontSize: 10,
                    color: Colors.blue,
                    fontWeight: FontWeight.w500,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
        ],
      ),
      trailing: SizedBox(
        width: 28,
        child: isSelected
            ? Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: primaryColor,
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.check, color: Colors.white, size: 16),
              )
            : Icon(Icons.radio_button_unchecked, color: secondaryTextColor),
      ),
      onTap: () {
        setState(() {
          _selectedBarberId = barber['id'];
          _selectedItems.clear();
          _barberAssignedVariantIds = {};
          _barberAssignedServiceIds = {};
        });
        _loadBarberAssignedServices(barber['id']);
      },
    );
  }

  // ============================================================
  // STAFF ROLE SELECTOR (barber / cashier / admin)
  // ============================================================

  bool get _canSetStaffRole =>
      _selectedSalonId != null && _ownedSalonIds.contains(_selectedSalonId);

  bool get _takesAppointments => _canSetStaffRole ? _isBarber : true;

  /// What is stored: admin > cashier > barber
  String get _staffRole =>
      _isAdmin ? 'admin' : (_isCashier ? 'cashier' : 'barber');

  bool get _isExistingMember => _existingTakes != null;

  /// Services this person already has in this salon (kept in the database
  /// even while desk-only). They show as "already assigned" (disabled), so
  /// going desk-only -> barber again must NOT demand new services.
  bool get _hasKeptServices =>
      _isExistingMember &&
      (_barberAssignedServiceIds.isNotEmpty ||
          _barberAssignedVariantIds.isNotEmpty);

  /// Owner changed the role of a person who is already in this salon.
  bool get _roleChangedForExisting =>
      _isExistingMember &&
      _canSetStaffRole &&
      (_staffRole != _existingRole || _takesAppointments != _existingTakes);

  /// A work schedule will be created (new barber, or desk-only -> barber).
  bool get _createsSchedule => _takesAppointments && _existingTakes != true;

  /// True when the Add / Save button may be shown.
  bool get _readyToAdd {
    if (_selectedBarberId == null || _selectedSalonId == null) return false;
    if (_isLoadingBarberServices) return false; // current role not known yet
    final items = _totalSelectedItems;
    if (!_isExistingMember) return !_takesAppointments || items > 0;
    if (_existingTakes == false) {
      // desk-only person: -> barber needs services, otherwise only a role change
      return _takesAppointments
          ? (items > 0 || _hasKeptServices)
          : _roleChangedForExisting;
    }
    // existing barber: add services and/or change the role
    return _takesAppointments
        ? (items > 0 || _roleChangedForExisting)
        : _roleChangedForExisting;
  }

  String get _roleSummary {
    final extra = _isAdmin ? 'Admin' : (_isCashier ? 'Cashier' : '');
    if (_isBarber && extra.isEmpty) return 'Employee only';
    if (_isBarber) return 'Employee + $extra';
    return '$extra (desk only)';
  }

  String get _roleDescription {
    final extra = _isAdmin
        ? 'Admin: cashier access + services, employees, offers, holidays, revenue and reports.'
        : 'Cashier: sees all employees\' appointments, takes payments, books for walk-in customers.';
    final plan =
        ' Extra access works while your business is on Silver or higher.';
    if (_isBarber) {
      return 'Also takes his / her own appointments. $extra$plan';
    }
    return 'Works at the desk only: no services or schedule needed, and customers will not see this person in the booking list. $extra$plan';
  }

  void _toggleRole(String role, bool value) {
    // Rule: at least one role always stays ticked. Nothing else is changed
    // behind the user's back, except "Admin includes Cashier".
    String? blocked;
    setState(() {
      switch (role) {
        case 'barber':
          if (!value && !_isCashier && !_isAdmin) {
            blocked = 'At least one role must stay selected';
            break;
          }
          _isBarber = value;
          break;
        case 'cashier':
          if (_isAdmin) break; // locked: included in Admin
          if (!value && !_isBarber) {
            blocked = 'At least one role must stay selected';
            break;
          }
          _isCashier = value;
          break;
        case 'admin':
          if (value) {
            _cashierBeforeAdmin = _isCashier;
            _isAdmin = true;
            _isCashier = true; // admin includes cashier
          } else {
            _isAdmin = false;
            // back to what was chosen before; a desk-only person keeps
            // Cashier so that a role is always selected
            _isCashier = _cashierBeforeAdmin || !_isBarber;
            _cashierBeforeAdmin = false;
          }
          break;
      }
    });
    if (blocked != null) _showSnackBar(blocked!, Colors.orange);
  }

  Widget _buildStaffRoleSelector() {
    if (_selectedBarberId == null || !_canSetStaffRole) {
      return const SizedBox.shrink();
    }
    final primaryColor = context.primaryColor;
    final textColor = context.textColor;
    final secondaryTextColor = context.secondaryTextColor;
    final cardColor = context.cardColor;

    Widget roleBox({
      required String role,
      required String title,
      required String subtitle,
      required bool value,
      bool enabled = true,
    }) {
      return CheckboxListTile(
        value: value,
        onChanged: enabled ? (v) => _toggleRole(role, v ?? false) : null,
        activeColor: primaryColor,
        contentPadding: EdgeInsets.zero,
        dense: true,
        controlAffinity: ListTileControlAffinity.leading,
        title: Text(
          title,
          style: TextStyle(fontWeight: FontWeight.w600, color: textColor),
        ),
        subtitle: Text(
          subtitle,
          style: TextStyle(fontSize: 12, color: secondaryTextColor),
        ),
      );
    }

    // Material paints the colour, so ListTile ink splashes stay visible
    return SizedBox(
      width: double.infinity,
      child: Material(
        color: cardColor,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: context.dividerColor),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.badge_outlined, color: primaryColor, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Role in this business',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                        color: textColor,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              roleBox(
                role: 'barber',
                title: 'Employee',
                subtitle: 'Takes customer appointments (services required)',
                value: _isBarber,
              ),
              roleBox(
                role: 'cashier',
                title: 'Cashier',
                subtitle: _isAdmin
                    ? 'Included in Admin'
                    : 'Front desk: all appointments, payments, Book / VIP',
                value: _isCashier,
                enabled: !_isAdmin,
              ),
              roleBox(
                role: 'admin',
                title: 'Admin',
                subtitle:
                    'Cashier + services, employees, offers, revenue, reports',
                value: _isAdmin,
              ),
              const SizedBox(height: 6),
              Text(
                _isBarber
                    ? 'Selected: $_roleSummary'
                    : 'Selected: $_roleSummary - no services needed.',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: primaryColor,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Small bar shown while the barber's already-assigned services load
  /// (replaces the spinner that lived in the old profile card).
  Widget _buildBarberServicesLoading() {
    if (!_isLoadingBarberServices) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: const LinearProgressIndicator(minHeight: 3),
      ),
    );
  }

  Widget _buildAddButton() {
    final isWeb = context.isWeb;
    final isDark = context.isDarkMode;
    final primaryColor = context.primaryColor;

    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(horizontal: isWeb ? 0 : 16, vertical: 8),
      alignment: isWeb ? Alignment.centerLeft : null,
      child: ElevatedButton(
        onPressed: _isLoading || _isSaving || _isLoadingBarberServices
            ? null
            : _addBarber,
        style: ElevatedButton.styleFrom(
          backgroundColor: primaryColor,
          foregroundColor: Colors.white,
          minimumSize: Size(isWeb ? 320 : double.infinity, isWeb ? 54 : 54),
          maximumSize: Size(isWeb ? 420 : double.infinity, isWeb ? 60 : 60),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          elevation: 4,
          shadowColor: isDark
              ? Colors.white.withValues(alpha: 0.1)
              : Colors.black.withValues(alpha: 0.3),
        ),
        child: _isSaving
            ? const SizedBox(
                height: 24,
                width: 24,
                child: CircularProgressIndicator(
                  color: Colors.white,
                  strokeWidth: 2,
                ),
              )
            : Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.person_add, size: 20),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      _isExistingMember
                          ? (_roleChangedForExisting && _totalSelectedItems == 0
                                ? 'Save Role'
                                : 'Save Changes')
                          : (isWeb
                                ? 'Add Employee to Selected Business'
                                : 'Add Employee'),
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  // ============================================================
  // BUILD METHOD
  // ============================================================

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final primaryColor = context.primaryColor;
    final backgroundColor = context.backgroundColor;
    final textColor = context.textColor;

    _isWeb = context.isWeb;

    final isLoading =
        _isLoading ||
        _isLoadingServices ||
        _isLoadingSalons ||
        _isLoadingSalonData ||
        !_isTimezoneLoaded;

    return Scaffold(
      backgroundColor: backgroundColor,
      appBar: AppBar(
        title: Text(
          'Add New Employee',
          style: TextStyle(
            fontSize: _isWeb ? 20 : 18,
            fontWeight: FontWeight.w600,
            color: Colors.white,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        backgroundColor: primaryColor,
        foregroundColor: Colors.white,
        centerTitle: _isWeb,
        elevation: 4,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.white),
          onPressed: () => Navigator.pop(context),
          tooltip: 'Back',
          splashRadius: 24,
        ),
        actions: [
          if (_totalSelectedItems > 0)
            Container(
              margin: const EdgeInsets.only(right: 8),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.check_circle, size: 16, color: Colors.white),
                  const SizedBox(width: 4),
                  Text(
                    '$_totalSelectedItems',
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                    ),
                  ),
                ],
              ),
            ),
          if (_readyToAdd && !isLoading)
            IconButton(
              icon: const Icon(Icons.check, color: Colors.white),
              onPressed: (_isLoading || _isSaving) ? null : _addBarber,
              tooltip: 'Add Employee',
              splashRadius: 24,
            ),
        ],
      ),
      body: SafeArea(
        child: isLoading
            ? Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    CircularProgressIndicator(color: primaryColor),
                    const SizedBox(height: 16),
                    Text(
                      _isTimezoneLoaded
                          ? 'Loading businesses...'
                          : 'Loading...',
                      style: TextStyle(color: textColor),
                    ),
                  ],
                ),
              )
            : Stack(
                children: [
                  Positioned.fill(
                    child: AbsorbPointer(
                      absorbing: _isSaving,
                      // narrow browser windows use the single-column layout
                      child: LayoutBuilder(
                        builder: (context, constraints) =>
                            _isWeb && constraints.maxWidth >= 900
                            ? _buildWebLayout()
                            : _buildMobileLayout(),
                      ),
                    ),
                  ),
                  if (_isSaving)
                    const Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: LinearProgressIndicator(),
                    ),
                ],
              ),
      ),
    );
  }

  Widget _buildWebLayout() {
    final backgroundColor = context.backgroundColor;
    final dividerColor = context.dividerColor;

    return Container(
      color: backgroundColor,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 380,
            margin: const EdgeInsets.all(16),
            child: SingleChildScrollView(
              child: Column(
                children: [
                  _buildSalonSection(),
                  const SizedBox(height: 16),
                  _buildSearchSection(),
                ],
              ),
            ),
          ),
          Container(
            width: 1,
            height: MediaQuery.of(context).size.height - 80,
            color: dividerColor,
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_selectedBarberId != null) ...[
                    _buildBarberServicesLoading(),
                    if (_canSetStaffRole) ...[
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 700),
                        child: _buildStaffRoleSelector(),
                      ),
                      const SizedBox(height: 24),
                    ],
                  ],
                  if (_takesAppointments) _buildServicesSection(),
                  const SizedBox(height: 24),
                  if (_readyToAdd) _buildAddButton(),
                  const SizedBox(height: 40),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileLayout() {
    final backgroundColor = context.backgroundColor;

    return Container(
      color: backgroundColor,
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildSalonSection(),
            const SizedBox(height: 24),
            _buildSearchSection(),
            const SizedBox(height: 24),
            if (_selectedBarberId != null) ...[
              _buildBarberServicesLoading(),
              if (_canSetStaffRole) ...[
                _buildStaffRoleSelector(),
                const SizedBox(height: 24),
              ],
            ],
            if (_takesAppointments) _buildServicesSection(),
            const SizedBox(height: 24),
            if (_readyToAdd) _buildAddButton(),
            const SizedBox(height: 32),
          ],
        ),
      ),
    );
  }
}