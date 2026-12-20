//  employee list screen eken edit click karama ena screen eka
import 'package:flutter/material.dart';
import 'package:flutter_application_1/theme/app_theme.dart';
import 'package:flutter_application_1/extensions/context_extensions.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class EditBarberServicesScreen extends StatefulWidget {
  final String barberId;
  final String salonId;

  const EditBarberServicesScreen({
    super.key,
    required this.barberId,
    required this.salonId,
  });

  @override
  State<EditBarberServicesScreen> createState() =>
      _EditBarberServicesScreenState();
}

class _EditBarberServicesScreenState extends State<EditBarberServicesScreen> {
  final supabase = Supabase.instance.client;

  bool _isLoading = true;
  bool _isProcessing = false;
  String? _loadError;

  // Barber details
  Map<String, dynamic> _barber = {};

  // Services with their variants
  List<Map<String, dynamic>> _services = [];

  // Salon barber ID
  int? _salonBarberId;

  // Role of this person in this salon
  String _staffRole = 'barber';
  bool _takesAppointments = true;

  // Gender and Age Category maps
  final Map<int, String> _genderMap = {};
  final Map<int, Map<String, dynamic>> _ageCategoryMap = {};

  // Categories list
  List<Map<String, dynamic>> _categories = [];

  // Search and filter
  String _searchQuery = '';
  int? _selectedCategoryId;

  // For expansion state - track expanded services
  final Set<int> _expandedServices = {};

  // ✅ Currency symbol (loaded from salon)
  String _salonCurrencySymbol = 'Rs.';

  // ✅ Web Scroll Controller
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    // ✅ FIX: PostFrameCallback for context safety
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
  // ✅ LOAD DATA — Optimized (N+1 fixed + single setState)
  // ============================================================
  Future<void> _loadData({bool showLoader = true}) async {
    if (!mounted) return;
    _loadError = null;
    if (showLoader) setState(() => _isLoading = true);

    try {
      // ✅ FIX: int.tryParse for invalid salon ID
      final salonIdInt = int.tryParse(widget.salonId);
      if (salonIdInt == null) {
        if (mounted) {
          _showSnackBar('Invalid business ID', Colors.red);
          Navigator.pop(context);
        }
        return;
      }

      // ============================================================
      // ✅ STEP 1: CHECK IF BARBER HAS ACTIVE ROLE
      // ============================================================
      final barberRoleCheck = await supabase
          .from('user_roles')
          .select('''
            status,
            role_id,
            roles!inner (
                name
            )
        ''')
          .eq('user_id', widget.barberId)
          .eq('roles.name', 'barber')
          .maybeSingle();

      if (!mounted) return;

      if (barberRoleCheck == null) {
        _showSnackBar('Employee role not found.', Colors.orange);
        Navigator.pop(context);
        return;
      }

      if (barberRoleCheck['status'] != 'active') {
        String statusMessage = 'Employee account is ';
        switch (barberRoleCheck['status']) {
          case 'inactive':
            statusMessage += 'deactivated.';
            break;
          case 'scheduled_for_deletion':
            statusMessage += 'scheduled for deletion.';
            break;
          case 'deleted':
            statusMessage += 'deleted.';
            break;
          default:
            statusMessage += 'not active.';
        }
        _showSnackBar(statusMessage, Colors.orange);
        Navigator.pop(context);
        return;
      }

      // ============================================================
      // ✅ STEP 2: CHECK IF PROFILE IS ACTIVE
      // ============================================================
      final profileCheck = await supabase
          .from('profiles')
          .select('is_active, is_blocked')
          .eq('id', widget.barberId)
          .maybeSingle();

      if (!mounted) return;

      if (profileCheck != null) {
        if (profileCheck['is_blocked'] == true) {
          _showSnackBar('Employee account is blocked.', Colors.red);
          Navigator.pop(context);
          return;
        }
        if (profileCheck['is_active'] == false) {
          _showSnackBar('Employee profile is inactive.', Colors.orange);
          Navigator.pop(context);
          return;
        }
      }

      // ============================================================
      // ✅ STEP 3: GET SALON BARBER ID
      // ============================================================
      final salonBarberResponse = await supabase
          .from('salon_barbers')
          .select('id, staff_role, takes_appointments')
          .eq('barber_id', widget.barberId)
          .eq('salon_id', salonIdInt)
          .maybeSingle();

      if (!mounted) return;

      if (salonBarberResponse == null) {
        _showSnackBar('Employee not found in this business.', Colors.orange);
        Navigator.pop(context);
        return;
      }

      _salonBarberId = salonBarberResponse['id'] as int;
      _staffRole = (salonBarberResponse['staff_role'] ?? 'barber').toString();
      _takesAppointments = salonBarberResponse['takes_appointments'] != false;

      // ============================================================
      // ✅ STEP 4: GET BARBER PROFILE DETAILS + SALON CURRENCY
      // ============================================================
      final profileFuture = supabase
          .from('profiles')
          .select('id, full_name, email, avatar_url')
          .eq('id', widget.barberId)
          .maybeSingle();

      final salonFuture = supabase
          .from('salons')
          .select('currency_symbol')
          .eq('id', salonIdInt)
          .maybeSingle();

      final results = await Future.wait([profileFuture, salonFuture]);

      if (!mounted) return;

      final profile = results[0];
      final salonInfo = results[1];

      // ✅ FIX: Dynamic currency symbol
      if (salonInfo != null) {
        _salonCurrencySymbol = salonInfo['currency_symbol'] as String? ?? 'Rs.';
      }

      if (profile != null) {
        _barber = profile;
      }

      // ============================================================
      // ✅ STEP 5: GET SALON CATEGORIES
      // ============================================================
      final categoriesResponse = await supabase
          .from('salon_categories')
          .select('id, display_name, icon_name, color')
          .eq('salon_id', salonIdInt)
          .eq('is_active', true)
          .order('display_order');

      if (!mounted) return;

      _categories = List<Map<String, dynamic>>.from(categoriesResponse);

      // ============================================================
      // ✅ STEP 6: GET GENDERS AND AGE CATEGORIES
      // ============================================================
      final gendersFuture = supabase
          .from('salon_genders')
          .select('id, display_name')
          .eq('salon_id', salonIdInt)
          .eq('is_active', true);

      final ageCategoriesFuture = supabase
          .from('salon_age_categories')
          .select('id, display_name, min_age, max_age')
          .eq('salon_id', salonIdInt)
          .eq('is_active', true);

      final genderAgeResults = await Future.wait([
        gendersFuture,
        ageCategoriesFuture,
      ]);

      if (!mounted) return;

      for (var g in genderAgeResults[0]) {
        _genderMap[g['id'] as int] = g['display_name'] as String;
      }

      for (var a in genderAgeResults[1]) {
        _ageCategoryMap[a['id'] as int] = {
          'display_name': a['display_name'],
          'min_age': a['min_age'],
          'max_age': a['max_age'],
        };
      }

      // ============================================================
      // ✅ STEP 7: GET BARBER'S CURRENT SERVICES
      // ============================================================
      final currentServices = await supabase
          .from('barber_services')
          .select('id, variant_id, service_id')
          .eq('salon_barber_id', _salonBarberId!);

      if (!mounted) return;

      if (currentServices.isEmpty) {
        setState(() {
          _services = [];
          _isLoading = false;
        });
        return;
      }

      // ============================================================
      // ✅ STEP 8: GET ALL SERVICE IDs
      // ============================================================
      final allServiceIds = currentServices
          .map((s) => s['service_id'] as int)
          .toSet()
          .toList();

      // ============================================================
      // ✅ STEP 9: GET SERVICE DETAILS
      // ============================================================
      final servicesResponse = await supabase
          .from('services')
          .select('id, name, description, category_id, icon_name')
          .inFilter('id', allServiceIds)
          .eq('is_active', true);

      if (!mounted) return;

      final Map<int, Map<String, dynamic>> serviceInfoMap = {};
      for (var service in servicesResponse) {
        final category = _categories.firstWhere(
          (c) => c['id'] == service['category_id'],
          orElse: () => {
            'display_name': 'Other',
            'icon_name': 'build',
            'color': '#FF6B8B',
          },
        );
        serviceInfoMap[service['id'] as int] = {
          'id': service['id'],
          'name': service['name'],
          'description': service['description'] ?? '',
          'category_id': service['category_id'],
          'category_name': category['display_name'],
          'category_icon': category['icon_name'],
          'category_color': category['color'],
          'icon_name': service['icon_name'] ?? category['icon_name'],
        };
      }

      // ============================================================
      // ✅ STEP 10: GROUP VARIANTS BY SERVICE — OPTIMIZED (N+1 FIX)
      // ============================================================
      final Map<int, List<Map<String, dynamic>>> variantsByService = {};
      final Map<int, bool> hasFullService = {};

      // ✅ FIRST: Collect all variant IDs
      final allVariantIds = <int>{};
      for (var item in currentServices) {
        final variantId = item['variant_id'] as int?;
        if (variantId != null) allVariantIds.add(variantId);
      }

      // ✅ SECOND: Batch fetch all variants in ONE query
      final Map<int, Map<String, dynamic>> variantInfoMap = {};
      if (allVariantIds.isNotEmpty) {
        final variantsBatch = await supabase
            .from('service_variants')
            .select(
              'id, price, duration, salon_gender_id, salon_age_category_id',
            )
            .inFilter('id', allVariantIds.toList());

        if (!mounted) return;

        for (var v in variantsBatch) {
          variantInfoMap[v['id'] as int] = v;
        }
      }

      // ✅ THIRD: Process with lookup (no DB calls in loop)
      for (var item in currentServices) {
        final serviceId = item['service_id'] as int;
        final variantId = item['variant_id'] as int?;

        if (!variantsByService.containsKey(serviceId)) {
          variantsByService[serviceId] = [];
          hasFullService[serviceId] = false;
        }

        if (variantId == null) {
          hasFullService[serviceId] = true;
        } else {
          final variant = variantInfoMap[variantId];
          if (variant != null) {
            final names = _variantNames(variant);

            variantsByService[serviceId]!.add({
              'id': variant['id'],
              'price': variant['price'],
              'duration': variant['duration'],
              'gender_id': variant['salon_gender_id'],
              'age_category_id': variant['salon_age_category_id'],
              'gender_name': names['gender'],
              'age_name': names['age'],
              'display_text': names['display'],
            });
          }
        }
      }

      // ============================================================
      // ✅ STEP 11: PROCESS AND BUILD SERVICES LIST
      // ============================================================
      final List<Map<String, dynamic>> processedServices = [];
      for (var serviceId in allServiceIds) {
        final serviceInfo = serviceInfoMap[serviceId];
        if (serviceInfo == null) continue;

        final variants = variantsByService[serviceId] ?? [];
        final hasFullServiceValue = hasFullService[serviceId] ?? false;

        processedServices.add({
          'id': serviceId,
          'name': serviceInfo['name'],
          'description': serviceInfo['description'],
          'category_id': serviceInfo['category_id'],
          'category_name': serviceInfo['category_name'],
          'category_icon': serviceInfo['category_icon'],
          'category_color': serviceInfo['category_color'],
          'icon_name': serviceInfo['icon_name'],
          'has_full_service': hasFullServiceValue,
          'variants': variants,
          'variant_count': variants.length,
          'has_variants': variants.isNotEmpty,
        });
      }

      // ============================================================
      // ✅ STEP 12: SORT SERVICES
      // ============================================================
      processedServices.sort((a, b) {
        final categoryCompare = (a['category_name'] as String).compareTo(
          b['category_name'] as String,
        );
        if (categoryCompare != 0) return categoryCompare;
        return (a['name'] as String).compareTo(b['name'] as String);
      });

      // ============================================================
      // ✅ STEP 13: SINGLE setState AT END
      // ============================================================
      if (mounted) {
        setState(() {
          _services = processedServices;
          _isLoading = false;
          _expandedServices.clear();
          for (var service in processedServices) {
            if (service['has_variants'] == true) {
              _expandedServices.add(service['id'] as int);
            }
          }
        });
      }

      debugPrint('✅ Loaded ${processedServices.length} services for barber');
    } catch (e) {
      debugPrint('❌ Error loading data: $e');
      if (mounted) {
        setState(() {
          _isLoading = false;
          if (_services.isEmpty) {
            _loadError =
                'Could not load the services.\n\nPlease check your connection and try again.';
          }
        });
        _showSnackBar(
          'Could not load data. Check your connection.',
          Colors.red,
        );
      }
    }
  }

  /// gender / age / display text of a variant (nothing "Unknown" is shown)
  Map<String, String> _variantNames(Map<String, dynamic> variant) {
    final gId = variant['salon_gender_id'];
    final aId = variant['salon_age_category_id'];
    final g = gId == null ? '' : (_genderMap[gId] ?? '');
    final ad = aId == null ? null : _ageCategoryMap[aId];
    final a = ad == null
        ? ''
        : '${ad['display_name']} (${ad['min_age']}-${ad['max_age']} yrs)';
    final d = [g, a].where((t) => t.isNotEmpty).join(' • ');
    return {'gender': g, 'age': a, 'display': d.isEmpty ? 'Standard' : d};
  }

  // ============================================================
  // ASSIGN VARIANTS DIALOG — with batch insert + close on success
  // ✅ FIX: mounted checks + parallel queries
  // ============================================================
  Future<void> _showAssignVariantsDialog(Map<String, dynamic> service) async {
    if (!mounted) return;

    // ✅ FIX: Parallel queries via Future.wait
    final List<dynamic> results;
    try {
      results = await Future.wait([
        supabase
            .from('service_variants')
            .select(
              'id, price, duration, salon_gender_id, salon_age_category_id',
            )
            .eq('service_id', service['id'])
            .eq('is_active', true),
        supabase
            .from('barber_services')
            .select('variant_id')
            .eq('salon_barber_id', _salonBarberId!)
            .eq('service_id', service['id']),
      ]);
    } catch (e) {
      debugPrint('❌ Error loading options: $e');
      _showSnackBar(
        'Could not load the options. Please try again.',
        Colors.red,
      );
      return;
    }

    if (!mounted) return;

    final allVariants = results[0];
    final assignedVariants = results[1];

    final Set<int> assignedVariantIds = {};
    for (var item in assignedVariants) {
      if (item['variant_id'] != null) {
        assignedVariantIds.add(item['variant_id'] as int);
      }
    }

    final List<Map<String, dynamic>> variantList = [];
    for (var variant in allVariants) {
      if (assignedVariantIds.contains(variant['id'])) continue;

      final names = _variantNames(variant);

      variantList.add({
        'id': variant['id'],
        'price': variant['price'],
        'duration': variant['duration'],
        'gender_id': variant['salon_gender_id'],
        'age_category_id': variant['salon_age_category_id'],
        'gender_name': names['gender'],
        'age_name': names['age'],
        'display_text': names['display'],
      });
    }

    // ✅ Handle empty state
    if (variantList.isEmpty) {
      if (!mounted) return;
      final isDark = context.isDarkMode;
      showDialog(
        context: context,
        builder: (dialogContext) => AlertDialog(
          backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          title: Row(
            children: [
              const Icon(Icons.info_outline, color: Colors.blue, size: 28),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'No Options Available',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isDark ? Colors.white : Colors.black87,
                  ),
                ),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'All options for this service are already assigned to this employee.',
                style: TextStyle(
                  color: isDark ? Colors.white70 : Colors.black87,
                ),
              ),
              const SizedBox(height: 16),
              if (service['has_full_service'] == true)
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: isDark
                        ? Colors.orange[800]!.withValues(alpha: 0.1)
                        : Colors.orange[50],
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'Note: This service currently has "Full Service" assigned.',
                    style: TextStyle(
                      color: isDark ? Colors.orange[300] : Colors.orange[700],
                    ),
                  ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(
                'OK',
                style: TextStyle(
                  color: isDark ? Colors.white60 : Colors.black87,
                ),
              ),
            ),
          ],
        ),
      );
      return;
    }

    final Set<int> selectedVariantIds = {};
    bool selectAll = false;

    if (!mounted) return;
    final screenWidth = MediaQuery.of(context).size.width;
    final bool isMobile = screenWidth < 600;

    if (!mounted) return;
    await showDialog(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final isDark = context.isDarkMode;

          void toggleSelectAll() {
            setDialogState(() {
              selectAll = !selectAll;
              if (selectAll) {
                selectedVariantIds.clear();
                for (var variant in variantList) {
                  selectedVariantIds.add(variant['id'] as int);
                }
              } else {
                selectedVariantIds.clear();
              }
            });
          }

          return AlertDialog(
            backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            titlePadding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            contentPadding: const EdgeInsets.fromLTRB(8, 20, 8, 8),
            actionsPadding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
            title: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppTheme.primary.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    _getIconForName(service['icon_name']),
                    color: AppTheme.primary,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Assign Options',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: isDark ? Colors.white : Colors.black87,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            content: Container(
              width: isMobile ? screenWidth * 0.85 : 450,
              constraints: BoxConstraints(
                maxWidth: isMobile ? screenWidth * 0.85 : 450,
                maxHeight: 450,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: isDark
                          ? Colors.green[800]!.withValues(alpha: 0.1)
                          : Colors.green[50],
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.check_circle,
                          size: 16,
                          color: isDark ? Colors.green[300] : Colors.green[700],
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '${variantList.length} option(s) available',
                            style: TextStyle(
                              fontSize: 12,
                              color: isDark
                                  ? Colors.green[300]
                                  : Colors.green[700],
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Text(
                        'Available Options',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                          color: isDark ? Colors.white : Colors.black87,
                        ),
                      ),
                      const Spacer(),
                      TextButton.icon(
                        onPressed: toggleSelectAll,
                        icon: Icon(
                          selectAll ? Icons.deselect : Icons.select_all,
                          size: 16,
                          color: AppTheme.primary,
                        ),
                        label: Text(
                          selectAll ? 'Deselect All' : 'Select All',
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppTheme.primary,
                          ),
                        ),
                        style: TextButton.styleFrom(
                          foregroundColor: AppTheme.primary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Expanded(
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: variantList.length,
                      separatorBuilder: (context, index) => Divider(
                        color: isDark ? Colors.grey[700] : Colors.grey[200],
                        height: 1,
                      ),
                      itemBuilder: (context, index) {
                        final variant = variantList[index];
                        final isSelected = selectedVariantIds.contains(
                          variant['id'],
                        );

                        return Container(
                          decoration: BoxDecoration(
                            color: isSelected
                                ? AppTheme.primary.withValues(alpha: 0.1)
                                : null,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: CheckboxListTile(
                            value: isSelected,
                            onChanged: (value) {
                              setDialogState(() {
                                if (value == true) {
                                  selectedVariantIds.add(variant['id'] as int);
                                } else {
                                  selectedVariantIds.remove(variant['id']);
                                }
                              });
                            },
                            title: Text(
                              variant['display_text'],
                              style: TextStyle(
                                fontWeight: FontWeight.w500,
                                fontSize: 12,
                                color: isDark ? Colors.white : Colors.black87,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              '$_salonCurrencySymbol ${variant['price']} • ${variant['duration']} min',
                              style: TextStyle(
                                fontSize: 11,
                                color: isDark
                                    ? Colors.white60
                                    : Colors.grey[600],
                              ),
                            ),
                            controlAffinity: ListTileControlAffinity.leading,
                            dense: true,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            checkboxShape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(4),
                            ),
                            activeColor: AppTheme.primary,
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: Text(
                  'Cancel',
                  style: TextStyle(
                    fontSize: 14,
                    color: isDark ? Colors.white60 : Colors.black87,
                  ),
                ),
              ),
              ElevatedButton(
                onPressed: () async {
                  if (_isProcessing) return; // double-tap guard
                  if (selectedVariantIds.isEmpty) {
                    if (mounted) {
                      _showSnackBar(
                        'Please select at least one option',
                        Colors.orange,
                      );
                    }
                    return;
                  }

                  if (!mounted) return;
                  setState(() => _isProcessing = true);
                  bool removedFull = false;

                  try {
                    // ✅ Delete full-service entry if exists
                    if (service['has_full_service'] == true) {
                      final fullServiceEntry = await supabase
                          .from('barber_services')
                          .select('id')
                          .eq('salon_barber_id', _salonBarberId!)
                          .eq('service_id', service['id'])
                          .filter('variant_id', 'is', 'null')
                          .maybeSingle();

                      if (fullServiceEntry != null) {
                        await supabase
                            .from('barber_services')
                            .delete()
                            .eq('id', fullServiceEntry['id']);
                        removedFull = true;
                      }
                    }

                    // ✅ FIX: Batch insert in ONE query
                    await supabase
                        .from('barber_services')
                        .insert(
                          selectedVariantIds
                              .map(
                                (variantId) => {
                                  'salon_barber_id': _salonBarberId!,
                                  'service_id': service['id'],
                                  'variant_id': variantId,
                                },
                              )
                              .toList(),
                        );

                    // ✅ FIX: Close dialog on success
                    if (dialogContext.mounted) {
                      Navigator.pop(dialogContext);
                    }

                    // ✅ Update local state
                    if (mounted) {
                      setState(() {
                        for (int i = 0; i < _services.length; i++) {
                          if (_services[i]['id'] == service['id']) {
                            _services[i]['has_full_service'] = false;

                            for (int variantId in selectedVariantIds) {
                              final variantData = variantList.firstWhere(
                                (v) => v['id'] == variantId,
                              );
                              final isAlreadyInList = _services[i]['variants']
                                  .any((v) => v['id'] == variantId);

                              if (!isAlreadyInList) {
                                _services[i]['variants'].add({
                                  'id': variantData['id'],
                                  'price': variantData['price'],
                                  'duration': variantData['duration'],
                                  'gender_id': variantData['gender_id'],
                                  'age_category_id':
                                      variantData['age_category_id'],
                                  'gender_name': variantData['gender_name'],
                                  'age_name': variantData['age_name'],
                                  'display_text': variantData['display_text'],
                                });
                              }
                            }
                            _services[i]['variant_count'] =
                                _services[i]['variants'].length;
                            _services[i]['has_variants'] =
                                _services[i]['variants'].isNotEmpty;
                            _expandedServices.add(service['id'] as int);
                            break;
                          }
                        }
                      });

                      // ✅ FIX: Success notification
                      _showSnackBar(
                        '${selectedVariantIds.length} option(s) assigned successfully!',
                        Colors.green,
                      );
                    }
                  } catch (e) {
                    debugPrint('❌ Error assigning options: $e');
                    // the full service was removed but the options failed:
                    // put it back so nothing is lost
                    if (removedFull) {
                      try {
                        await supabase.from('barber_services').insert({
                          'salon_barber_id': _salonBarberId!,
                          'service_id': service['id'],
                          'variant_id': null,
                        });
                      } catch (_) {}
                    }
                    if (mounted) {
                      if (e.toString().contains('23505') ||
                          e.toString().contains('duplicate key')) {
                        _showSnackBar(
                          'This option is already assigned!',
                          Colors.orange,
                        );
                      } else {
                        _showSnackBar(
                          'Could not assign the options. Please try again.',
                          Colors.red,
                        );
                      }
                    }
                  } finally {
                    if (mounted) setState(() => _isProcessing = false);
                  }
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primary,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                ),
                child: const Text(
                  'Assign Selected',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  // ============================================================
  // REMOVE SERVICE — with batch delete
  // ============================================================
  Future<void> _removeService(Map<String, dynamic> service) async {
    final hasVariants = (service['variants'] as List).isNotEmpty;
    final message = hasVariants
        ? "Are you sure you want to remove '${service['name']}' and all its ${(service['variants'] as List).length} options?"
        : "Are you sure you want to remove '${service['name']}' from this employee?";

    if (!mounted) return;
    final isDark = context.isDarkMode;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            const Icon(
              Icons.warning_amber_rounded,
              color: Colors.red,
              size: 28,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Remove Service',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: isDark ? Colors.white : Colors.black87),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              message,
              style: TextStyle(color: isDark ? Colors.white : Colors.black87),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.red.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                '⚠️ This action cannot be undone!',
                style: TextStyle(
                  fontSize: 12,
                  color: isDark ? Colors.red[300] : Colors.red,
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(
              'Cancel',
              style: TextStyle(color: isDark ? Colors.white60 : Colors.black87),
            ),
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
            child: const Text('Remove'),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    if (!mounted) return;
    setState(() => _isProcessing = true);

    try {
      // ✅ FIX: Batch delete in ONE query
      await supabase
          .from('barber_services')
          .delete()
          .eq('salon_barber_id', _salonBarberId!)
          .eq('service_id', service['id']);

      if (mounted) {
        setState(() {
          _services.removeWhere((s) => s['id'] == service['id']);
        });
        _showSnackBar('Service removed successfully', Colors.green);
      }
    } catch (e) {
      debugPrint('❌ Error removing service: $e');
      if (mounted) {
        _showSnackBar(
          'Could not remove the service. Please try again.',
          Colors.red,
        );
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  // ============================================================
  // REMOVE VARIANT
  // ============================================================
  Future<void> _removeVariant(
    Map<String, dynamic> service,
    Map<String, dynamic> variant,
  ) async {
    if (!mounted) return;
    final isDark = context.isDarkMode;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            const Icon(
              Icons.warning_amber_rounded,
              color: Colors.red,
              size: 28,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Remove Option',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: isDark ? Colors.white : Colors.black87),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              "Are you sure you want to remove '${variant['display_text']}' from '${service['name']}'?",
              style: TextStyle(color: isDark ? Colors.white : Colors.black87),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.red.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                '⚠️ This action cannot be undone!',
                style: TextStyle(
                  fontSize: 12,
                  color: isDark ? Colors.red[300] : Colors.red,
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(
              'Cancel',
              style: TextStyle(color: isDark ? Colors.white60 : Colors.black87),
            ),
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
            child: const Text('Remove'),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    if (!mounted) return;
    setState(() => _isProcessing = true);

    try {
      await supabase
          .from('barber_services')
          .delete()
          .eq('salon_barber_id', _salonBarberId!)
          .eq('service_id', service['id'])
          .eq('variant_id', variant['id']);

      if (mounted) {
        setState(() {
          for (int i = 0; i < _services.length; i++) {
            if (_services[i]['id'] == service['id']) {
              (_services[i]['variants'] as List).removeWhere(
                (v) => v['id'] == variant['id'],
              );
              _services[i]['variant_count'] =
                  (_services[i]['variants'] as List).length;
              _services[i]['has_variants'] =
                  (_services[i]['variants'] as List).isNotEmpty;
              break;
            }
          }
          // nothing assigned any more: the service leaves the list
          _services.removeWhere(
            (s) =>
                s['id'] == service['id'] &&
                (s['variants'] as List).isEmpty &&
                s['has_full_service'] != true,
          );
        });
        _showSnackBar('Option removed successfully', Colors.green);
      }
    } catch (e) {
      debugPrint('❌ Error removing option: $e');
      if (mounted) {
        _showSnackBar(
          'Could not remove the option. Please try again.',
          Colors.red,
        );
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  // ============================================================
  // ADD SERVICE
  // ============================================================
  Future<void> _addService() async {
    if (_salonBarberId == null) {
      if (mounted) {
        _showSnackBar('Employee record not found', Colors.red);
      }
      return;
    }

    if (!mounted) return;
    final result = await context.push(
      '/owner/salon/${widget.salonId}/barber/${widget.barberId}/add-service',
      extra: {
        'salonBarberId': _salonBarberId,
        'barberName': _barber['full_name'],
      },
    );

    if (result == true && mounted) {
      await _loadData();
      if (mounted) {
        _showSnackBar('Saved successfully!', Colors.green);
      }
    }
  }

  // ============================================================
  // EXPAND/COLLAPSE FUNCTIONS
  // ============================================================
  void _toggleExpand(int serviceId) {
    if (!mounted) return;
    setState(() {
      if (_expandedServices.contains(serviceId)) {
        _expandedServices.remove(serviceId);
      } else {
        _expandedServices.add(serviceId);
      }
    });
  }

  // ============================================================
  // HELPERS
  // ============================================================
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

  List<Map<String, dynamic>> get _filteredServices {
    return _services.where((service) {
      final matchesSearch =
          _searchQuery.isEmpty ||
          (service['name'] as String).toLowerCase().contains(
            _searchQuery.toLowerCase(),
          ) ||
          ((service['description'] as String?)?.toLowerCase().contains(
                _searchQuery.toLowerCase(),
              ) ??
              false);

      final matchesCategory =
          _selectedCategoryId == null ||
          service['category_id'] == _selectedCategoryId;

      return matchesSearch && matchesCategory;
    }).toList();
  }

  // ✅ FIX: Added missing icons
  IconData _getIconForName(String? iconName) {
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
      case 'cut':
        return Icons.cut;
      case 'water_drop':
        return Icons.water_drop;
      case 'masks':
        return Icons.masks;
      case 'spa_outlined':
        return Icons.spa_outlined;
      default:
        return Icons.build;
    }
  }

  // ============================================================
  // PRICE-LIST STYLE SERVICE LIST (category -> service -> variant)
  // ============================================================
  static const List<Color> _categoryAccentPalette = [
    Color(0xFFD81B60),
    Color(0xFF1E88E5),
    Color(0xFF43A047),
    Color(0xFFFB8C00),
    Color(0xFF8E24AA),
    Color(0xFF00ACC1),
    Color(0xFFE53935),
    Color(0xFF3949AB),
  ];

  List<String> get _serifFallback => const [
    'Georgia',
    'Times New Roman',
    'serif',
  ];

  Color _categoryAccent(dynamic raw, int fallbackIndex) {
    try {
      if (raw is int) return Color(raw);
      if (raw is String && raw.trim().isNotEmpty) {
        var hex = raw.trim().replaceAll('#', '').replaceAll('0x', '');
        if (hex.length == 6) hex = 'FF$hex';
        if (hex.length == 8) return Color(int.parse(hex, radix: 16));
      }
    } catch (_) {}
    return _categoryAccentPalette[fallbackIndex %
        _categoryAccentPalette.length];
  }

  Map<String, List<Map<String, dynamic>>> _groupByCategory(
    List<Map<String, dynamic>> services,
  ) {
    final Map<String, List<Map<String, dynamic>>> grouped = {};
    for (final s in services) {
      final name = (s['category_name'] ?? 'Other').toString();
      grouped.putIfAbsent(name, () => []).add(s);
    }
    return grouped;
  }

  Widget _buildCategorySection(
    String catName,
    List<Map<String, dynamic>> services,
    int catIndex,
  ) {
    final isDark = context.isDarkMode;
    final catColor = _categoryAccent(
      services.first['category_color'],
      catIndex,
    );

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 16),
      decoration: BoxDecoration(
        color: catColor.withValues(alpha: isDark ? 0.10 : 0.08),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: catColor.withValues(alpha: 0.22)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Text(
              catName,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: 'serif',
                fontFamilyFallback: _serifFallback,
                fontStyle: FontStyle.italic,
                fontSize: 21,
                fontWeight: FontWeight.w600,
                color: catColor,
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
                    catColor.withValues(alpha: 0.1),
                    catColor.withValues(alpha: 0.9),
                    catColor.withValues(alpha: 0.1),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          ...List.generate(services.length, (i) {
            return _buildServiceBlock(services[i], i, catColor);
          }),
        ],
      ),
    );
  }

  Widget _buildServiceBlock(
    Map<String, dynamic> service,
    int index,
    Color catColor,
  ) {
    final isDark = context.isDarkMode;
    final variants = service['variants'] as List;
    final hasVariants = variants.isNotEmpty;
    final hasFullService = service['has_full_service'] == true;
    final isExpanded = _expandedServices.contains(service['id']);
    final textColor = isDark ? Colors.white : Colors.black87;
    final mutedColor = isDark ? Colors.white60 : Colors.grey[600];
    final description = service['description'];

    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Text(
                  '${index + 1}. ${(service['name'] ?? '').toString().toUpperCase()}',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.3,
                    color: textColor,
                  ),
                ),
              ),
              if (hasVariants)
                SizedBox(
                  width: 30,
                  height: 30,
                  child: IconButton(
                    icon: Icon(
                      isExpanded ? Icons.expand_less : Icons.expand_more,
                      color: mutedColor,
                      size: 18,
                    ),
                    onPressed: () => _toggleExpand(service['id']),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                  ),
                ),
              SizedBox(
                width: 30,
                height: 30,
                child: IconButton(
                  icon: const Icon(Icons.delete, color: Colors.red, size: 17),
                  onPressed: _isProcessing
                      ? null
                      : () => _removeService(service),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                ),
              ),
            ],
          ),
          if (description is String && description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                description,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontStyle: FontStyle.italic,
                  color: mutedColor,
                ),
              ),
            ),
          if (hasFullService && !hasVariants)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.check_circle,
                    size: 12,
                    color: isDark ? Colors.green[300] : Colors.green[700],
                  ),
                  const SizedBox(width: 4),
                  Text(
                    'Full Service Assigned',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                      color: isDark ? Colors.green[300] : Colors.green[700],
                    ),
                  ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(left: 22, top: 2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (hasVariants && isExpanded)
                  ...variants.map(
                    (variant) => _buildVariantRow(
                      service,
                      variant as Map<String, dynamic>,
                      catColor,
                    ),
                  )
                else if (hasVariants)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text(
                      '${variants.length} option(s) assigned',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontStyle: FontStyle.italic,
                        color: isDark ? Colors.green[300] : Colors.green[700],
                      ),
                    ),
                  )
                else if (!hasFullService)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text(
                      'No options assigned',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontStyle: FontStyle.italic,
                        color: mutedColor,
                      ),
                    ),
                  ),
                InkWell(
                  onTap: _isProcessing
                      ? null
                      : () => _showAssignVariantsDialog(service),
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.add_circle_outline,
                          size: 14,
                          color: AppTheme.primary,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'Assign Options',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.primary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildVariantRow(
    Map<String, dynamic> service,
    Map<String, dynamic> variant,
    Color catColor,
  ) {
    final isDark = context.isDarkMode;
    final textColor = isDark ? Colors.white : Colors.black87;
    final mutedColor = isDark ? Colors.white60 : Colors.grey[600];

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 5,
            height: 5,
            decoration: BoxDecoration(
              color: catColor.withValues(alpha: 0.85),
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${variant['display_text']}',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: textColor,
                  ),
                ),
                if (variant['duration'] != null)
                  Text(
                    '${variant['duration']} mins',
                    style: TextStyle(fontSize: 11, color: mutedColor),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '$_salonCurrencySymbol ${variant['price'] ?? 0}',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: textColor,
            ),
          ),
          const SizedBox(width: 4),
          SizedBox(
            width: 26,
            height: 26,
            child: IconButton(
              icon: const Icon(
                Icons.remove_circle_outline,
                color: Colors.red,
                size: 16,
              ),
              onPressed: _isProcessing
                  ? null
                  : () => _removeVariant(service, variant),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(),
              splashRadius: 14,
            ),
          ),
        ],
      ),
    );
  }

  // ============================================================
  // WEB VIEW
  // ============================================================
  Widget _buildWebView() {
    final filteredServices = _filteredServices;
    final isDark = context.isDarkMode;

    if (filteredServices.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.inbox,
              size: 64,
              color: isDark ? Colors.white70 : Colors.grey[400],
            ),
            const SizedBox(height: 16),
            Text(
              _takesAppointments
                  ? 'No services assigned yet'
                  : 'Desk-only staff do not take appointments, so no services are needed',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 16,
                color: isDark ? Colors.white60 : Colors.grey[600],
              ),
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: _addService,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primary,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: Text(
                _takesAppointments ? 'Assign New Service' : 'Change role',
              ),
            ),
          ],
        ),
      );
    }

    final grouped = _groupByCategory(filteredServices);
    final entries = grouped.entries.toList();

    // Scrollbar spans the full screen width (far-right edge). The 1200px
    // centering is applied via horizontal padding, so content looks the same.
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
          child: ListView(
            controller: _scrollController,
            padding: EdgeInsets.symmetric(horizontal: side + 16, vertical: 16),
            children: [
              Wrap(
                spacing: 16,
                runSpacing: 0,
                crossAxisAlignment: WrapCrossAlignment.start,
                children: List.generate(entries.length, (i) {
                  return SizedBox(
                    width: 380,
                    child: _buildCategorySection(
                      entries[i].key,
                      entries[i].value,
                      i,
                    ),
                  );
                }),
              ),
            ],
          ),
        );
      },
    );
  }

  // ============================================================
  // MOBILE VIEW
  // ============================================================
  Widget _buildMobileView() {
    final filteredServices = _filteredServices;
    final screenWidth = MediaQuery.of(context).size.width;
    final isDark = context.isDarkMode;

    if (filteredServices.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.inbox,
              size: 64,
              color: isDark ? Colors.white70 : Colors.grey[400],
            ),
            const SizedBox(height: 16),
            Text(
              _takesAppointments
                  ? 'No services assigned yet'
                  : 'Desk-only staff do not take appointments, so no services are needed',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 16,
                color: isDark ? Colors.white60 : Colors.grey[600],
              ),
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: _addService,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primary,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: Text(
                _takesAppointments ? 'Assign New Service' : 'Change role',
              ),
            ),
          ],
        ),
      );
    }

    final grouped = _groupByCategory(filteredServices);
    final entries = grouped.entries.toList();

    return ListView(
      padding: EdgeInsets.symmetric(
        horizontal: screenWidth < 400 ? 8 : 12,
        vertical: 12,
      ),
      children: [
        ...List.generate(entries.length, (i) {
          return _buildCategorySection(entries[i].key, entries[i].value, i);
        }),
      ],
    );
  }

  // ============================================================
  // ✅ MAIN BUILD METHOD
  // ============================================================
  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.of(context).size.width;
    final bool isWeb = screenWidth > 800;
    final isDark = context.isDarkMode;

    return Scaffold(
      backgroundColor: isDark ? const Color(0xFF121212) : Colors.white,
      appBar: AppBar(
        title: Text(
          '${_barber['full_name'] ?? 'Employee'} - Services',
          style: const TextStyle(color: Colors.white),
        ),
        backgroundColor: AppTheme.primary,
        foregroundColor: Colors.white,
        centerTitle: isWeb,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.white),
          onPressed: () => Navigator.pop(context),
          tooltip: 'Back',
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.badge_outlined, color: Colors.white),
            onPressed: _isProcessing ? null : _addService,
            tooltip: 'Role',
          ),
          IconButton(
            icon: const Icon(Icons.add, color: Colors.white),
            onPressed: _isProcessing ? null : _addService,
            tooltip: 'Assign New Service',
          ),
        ],
      ),
      body: SafeArea(
        child: _isLoading
            ? Center(child: CircularProgressIndicator(color: AppTheme.primary))
            : _loadError != null
            ? _buildLoadError()
            : isWeb
            ? _buildWebLayout()
            : _buildMobileLayout(),
      ),
    );
  }

  Widget _buildLoadError() {
    final isDark = context.isDarkMode;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.cloud_off,
              size: 64,
              color: isDark ? Colors.white70 : Colors.grey[400],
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

  Widget _buildWebLayout() {
    final isDark = context.isDarkMode;

    // Header (role banner + search) stays centered at max 1200px.
    // The scrollable list below spans the FULL screen width so the scrollbar
    // sits at the far-right edge of the screen.
    return Container(
      color: isDark ? const Color(0xFF121212) : Colors.white,
      child: Column(
        children: [
          Center(
            child: Container(
              constraints: const BoxConstraints(maxWidth: 1200),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [_buildRoleBanner(), _buildSearchAndFilter()],
              ),
            ),
          ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () => _loadData(showLoader: false),
              color: AppTheme.primary,
              child: _buildWebView(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileLayout() {
    return Column(
      children: [
        _buildRoleBanner(),
        _buildSearchAndFilter(),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () => _loadData(showLoader: false),
            color: AppTheme.primary,
            child: _buildMobileView(),
          ),
        ),
      ],
    );
  }

  /// Shows the role of this person (nothing for a plain barber)
  Widget _buildRoleBanner() {
    if (_staffRole == 'barber' && _takesAppointments) {
      return const SizedBox.shrink();
    }
    final isDark = context.isDarkMode;
    final name = _staffRole == 'admin' ? 'Admin' : 'Cashier';
    final text = _takesAppointments
        ? 'Role: Employee + $name'
        : 'Role: $name (desk only) – not shown to customers, no appointments';
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.deepPurple.withValues(alpha: isDark ? 0.18 : 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.deepPurple.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Icon(
            Icons.badge,
            size: 18,
            color: isDark ? Colors.deepPurple[200] : Colors.deepPurple,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: isDark ? Colors.deepPurple[200] : Colors.deepPurple,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchAndFilter() {
    final isDark = context.isDarkMode;

    return Container(
      padding: const EdgeInsets.all(16),
      color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      child: Column(
        children: [
          TextField(
            onChanged: (value) {
              setState(() {
                _searchQuery = value;
              });
            },
            style: TextStyle(color: isDark ? Colors.white : Colors.black87),
            decoration: InputDecoration(
              hintText: 'Search services...',
              hintStyle: TextStyle(
                color: isDark ? Colors.white70 : Colors.grey,
              ),
              prefixIcon: Icon(
                Icons.search,
                color: isDark ? Colors.white70 : Colors.grey,
              ),
              suffixIcon: _searchQuery.isNotEmpty
                  ? IconButton(
                      icon: Icon(
                        Icons.clear,
                        color: isDark ? Colors.white70 : Colors.grey,
                      ),
                      onPressed: () => setState(() => _searchQuery = ''),
                    )
                  : null,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(
                  color: isDark ? Colors.grey[700]! : Colors.grey[300]!,
                ),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: AppTheme.primary, width: 2),
              ),
              filled: true,
              fillColor: isDark ? const Color(0xFF2A2A2A) : Colors.white,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 12,
              ),
            ),
          ),
          const SizedBox(height: 12),

          SizedBox(
            height: 45,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                FilterChip(
                  label: Text(
                    'All',
                    style: TextStyle(
                      color: isDark ? Colors.white : Colors.black87,
                    ),
                  ),
                  selected: _selectedCategoryId == null,
                  onSelected: (_) => setState(() => _selectedCategoryId = null),
                  selectedColor: AppTheme.primary.withValues(alpha: 0.2),
                  checkmarkColor: AppTheme.primary,
                  backgroundColor: isDark
                      ? const Color(0xFF2A2A2A)
                      : Colors.grey[100],
                ),
                const SizedBox(width: 8),
                ..._categories.map((category) {
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: FilterChip(
                      label: Text(
                        category['display_name'],
                        style: TextStyle(
                          color: isDark ? Colors.white : Colors.black87,
                        ),
                      ),
                      selected: _selectedCategoryId == category['id'],
                      onSelected: (_) => setState(() {
                        _selectedCategoryId = category['id'] as int;
                      }),
                      selectedColor: AppTheme.primary.withValues(alpha: 0.2),
                      checkmarkColor: AppTheme.primary,
                      backgroundColor: isDark
                          ? const Color(0xFF2A2A2A)
                          : Colors.grey[100],
                    ),
                  );
                }),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
