import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter_application_1/extensions/context_extensions.dart';
import 'package:flutter_application_1/theme/app_theme.dart';
import 'package:flutter_application_1/services/currency_service.dart';
import 'package:flutter_application_1/widgets/service_menu_editor.dart';

class AddServiceScreen extends StatefulWidget {
  final int salonId;
  final int? salonBarberId;
  final String? barberName;
  final bool isEditing;
  final int? serviceId;

  const AddServiceScreen({
    super.key,
    required this.salonId,
    this.salonBarberId,
    this.barberName,
    this.isEditing = false,
    this.serviceId,
  });

  @override
  State<AddServiceScreen> createState() => _AddServiceScreenState();
}

class _AddServiceScreenState extends State<AddServiceScreen> {
  // ==================== SERVICES ====================
  final CurrencyService _currencyService = CurrencyService.instance;
  final supabase = Supabase.instance.client;

  // ==================== SALON CHECK ====================
  bool _isCheckingSalon = true;
  String? _salonError; // null = salon is valid and belongs to this owner
  String _salonName = '';
  String _salonCurrencyCode = 'LKR';

  // ==================== SAVE STATE ====================
  /// True once the editor saved successfully, so the previous screen
  /// (the dashboard) refreshes when we go back.
  bool _didSave = false;

  // ============================================
  // CURRENCY GETTERS (for the example prices in the guide)
  // ============================================
  String get _salonCurrencySymbol =>
      _currencyService.getSymbol(_salonCurrencyCode);

  bool get _currencyUsesDecimals =>
      _currencyService.getInfo(_salonCurrencyCode).decimals > 0;

  String get _examplePrice {
    if (_currencyUsesDecimals) return '$_salonCurrencySymbol${15.00}';
    return '$_salonCurrencySymbol${1500}';
  }

  String get _examplePriceFemale {
    if (_currencyUsesDecimals) return '$_salonCurrencySymbol${18.00}';
    return '$_salonCurrencySymbol${1800}';
  }

  String get _examplePriceChild {
    if (_currencyUsesDecimals) return '$_salonCurrencySymbol${4.00}';
    return '$_salonCurrencySymbol${400}';
  }

  @override
  void initState() {
    super.initState();
    _loadAndCheckSalon();
  }

  // ============================================
  // SALON CHECK
  // Makes sure the salon id that came from the dashboard really exists,
  // is active and belongs to the logged-in owner. Everything the editor
  // saves goes to THIS salon (widget.salonId).
  // ============================================
  Future<void> _loadAndCheckSalon() async {
    try {
      final userId = supabase.auth.currentUser?.id;
      final response = await supabase
          .from('salons')
          .select('id, name, owner_id, is_active, currency_code')
          .eq('id', widget.salonId)
          .maybeSingle();

      if (!mounted) return;

      if (userId == null) {
        setState(() {
          _salonError = 'Please log in again.';
          _isCheckingSalon = false;
        });
        return;
      }

      if (response == null) {
        setState(() {
          _salonError =
              'This salon was not found. Go back and select a salon again.';
          _isCheckingSalon = false;
        });
        return;
      }

      if (response['owner_id'] != userId) {
        setState(() {
          _salonError = "This salon doesn't belong to your account.";
          _isCheckingSalon = false;
        });
        return;
      }

      if (response['is_active'] == false) {
        setState(() {
          _salonError = 'This salon is not active.';
          _isCheckingSalon = false;
        });
        return;
      }

      final currency = response['currency_code'] as String?;
      setState(() {
        _salonName = (response['name'] ?? 'Salon').toString();
        if (currency != null && currency.isNotEmpty) {
          _salonCurrencyCode = currency;
        }
        _salonError = null;
        _isCheckingSalon = false;
      });
      debugPrint(
        '✅ Add Service → salon ${widget.salonId} "$_salonName" ($_salonCurrencyCode)',
      );
    } catch (e) {
      debugPrint('Error checking salon: $e');
      if (!mounted) return;
      setState(() {
        _salonError =
            "Couldn't verify the salon. Please check your internet connection and try again.";
        _isCheckingSalon = false;
      });
    }
  }

  // ============================================
  // AFTER A SUCCESSFUL SAVE
  // ============================================
  Future<void> _handleSaved() async {
    _didSave = true;
    if (widget.salonBarberId != null) {
      await _assignServicesToBarber();
    }
  }

  /// When this screen was opened for a specific barber, every service /
  /// variant of the salon is linked to that barber (existing links are
  /// kept, only the missing ones are added).
  Future<void> _assignServicesToBarber() async {
    final barberId = widget.salonBarberId;
    if (barberId == null) return;

    try {
      final services = await supabase
          .from('services')
          .select('id')
          .eq('salon_id', widget.salonId)
          .eq('is_active', true);
      final serviceIds = services.map<int>((s) => s['id'] as int).toList();
      if (serviceIds.isEmpty) return;

      final variants = await supabase
          .from('service_variants')
          .select('id, service_id, price')
          .inFilter('service_id', serviceIds)
          .eq('is_active', true);

      final existing = await supabase
          .from('barber_services')
          .select('service_id, variant_id')
          .eq('salon_barber_id', barberId)
          .inFilter('service_id', serviceIds);

      final existingKeys = <String>{
        for (final e in existing) '${e['service_id']}_${e['variant_id']}',
      };

      final rows = <Map<String, dynamic>>[];
      final servicesWithVariants = <int>{};

      for (final v in variants) {
        final sid = v['service_id'] as int;
        servicesWithVariants.add(sid);
        if (existingKeys.contains('${sid}_${v['id']}')) continue;
        rows.add({
          'salon_barber_id': barberId,
          'service_id': sid,
          'variant_id': v['id'],
          'custom_price': v['price'],
        });
      }

      // Services without any variant: link the service itself
      for (final sid in serviceIds) {
        if (servicesWithVariants.contains(sid)) continue;
        if (existingKeys.contains('${sid}_null')) continue;
        rows.add({'salon_barber_id': barberId, 'service_id': sid});
      }

      if (rows.isNotEmpty) {
        await supabase.from('barber_services').insert(rows);
      }
    } catch (e) {
      debugPrint('Error assigning services to barber: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            "Services saved, but couldn't link them to the barber. Please try again.",
          ),
          backgroundColor: Colors.orange,
        ),
      );
    }
  }

  // ============================================
  // HIERARCHY GUIDE ("How this works")
  // Every row is built by the same two helpers (service row / variant row)
  // so Service 1 and Service 2 always line up exactly the same way.
  // ============================================
  Widget _buildHierarchyGuideCard(bool isDark) {
    // Width of the "label + arrow" slot. Rows without a label keep the same
    // empty space, so the tree is always aligned.
    const double slotWidth = 90; // 66 (label) + 24 (arrow)

    final Color treeColor = isDark ? Colors.white38 : Colors.grey[400]!;
    final Color textColor = isDark ? Colors.white : Colors.black87;
    final Color subTextColor = isDark ? Colors.white70 : Colors.grey[700]!;

    TextStyle treeStyle({bool bold = false}) => TextStyle(
      fontFamily: 'monospace',
      fontSize: 12,
      fontWeight: bold ? FontWeight.bold : FontWeight.normal,
      color: treeColor,
    );

    // [label] [arrow]  → only on the first row of each level
    Widget slot(String? label, Color color) {
      if (label == null) return const SizedBox(width: slotWidth);
      return SizedBox(
        width: slotWidth,
        child: Row(
          children: [
            Container(
              width: 66,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(6),
              ),
              alignment: Alignment.center,
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Icon(Icons.arrow_forward, size: 12, color: color),
            ),
          ],
        ),
      );
    }

    // Category row
    Widget categoryRow() => Row(
      children: [
        slot('Category', Colors.orange),
        const Icon(Icons.folder, size: 15, color: Colors.orange),
        const SizedBox(width: 8),
        Text(
          'Hair',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.bold,
            color: textColor,
          ),
        ),
      ],
    );

    // Service row:  ├─ ① 🔧 Hair Cut   /   └─ ② 💧 Hair Wash
    Widget serviceRow({
      String? label,
      required String number,
      required IconData icon,
      required String name,
      required bool isLast,
    }) {
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Row(
          children: [
            slot(label, Colors.blue),
            Text(isLast ? '└─' : '├─', style: treeStyle(bold: true)),
            const SizedBox(width: 6),
            Text(
              number,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: Colors.blue,
              ),
            ),
            const SizedBox(width: 6),
            Icon(icon, size: 13, color: Colors.blue),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                name,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: textColor,
                ),
              ),
            ),
          ],
        ),
      );
    }

    // Variant row:  │  ├─ ① text   (parent not last → "│", parent last → blank)
    Widget variantRow({
      String? label,
      required String number,
      required String text,
      required bool parentIsLast,
      required bool isLast,
    }) {
      final prefix = '${parentIsLast ? '   ' : '│  '}${isLast ? '└─' : '├─'}';
      return Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Row(
          children: [
            slot(label, Colors.purple),
            Text(prefix, style: treeStyle()),
            const SizedBox(width: 6),
            Text(
              number,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: Colors.purple,
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                text,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: subTextColor),
              ),
            ),
          ],
        ),
      );
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      elevation: 1,
      color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: AppTheme.primary.withValues(alpha: 0.25)),
      ),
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
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    Icons.account_tree,
                    color: AppTheme.primary,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'How this works',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      color: textColor,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Each category can hold many services, and each service can '
              'have many variants (by name, gender, age, price and duration).',
              style: TextStyle(
                fontSize: 11,
                color: isDark ? Colors.white60 : Colors.grey[600],
              ),
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              decoration: BoxDecoration(
                color: isDark ? const Color(0xFF2A2A2A) : Colors.grey[50],
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: isDark ? Colors.grey[700]! : Colors.grey[200]!,
                ),
              ),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 300),
                  child: IntrinsicWidth(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        categoryRow(),

                        // ── Service 1 : Hair Cut ──
                        serviceRow(
                          label: 'Service',
                          number: '①',
                          icon: Icons.content_cut,
                          name: 'Hair Cut',
                          isLast: false,
                        ),
                        variantRow(
                          label: 'Variant',
                          number: '①',
                          text: 'Male • Adult   $_examplePrice • 30 min',
                          parentIsLast: false,
                          isLast: false,
                        ),
                        variantRow(
                          number: '②',
                          text: 'Female • Child   $_examplePriceFemale • 45 min',
                          parentIsLast: false,
                          isLast: true,
                        ),

                        // ── Service 2 : Hair Wash ──
                        serviceRow(
                          number: '②',
                          icon: Icons.water_drop,
                          name: 'Hair Wash',
                          isLast: true,
                        ),
                        variantRow(
                          number: '①',
                          text: 'Short hair   Free • 15 min',
                          parentIsLast: true,
                          isLast: false,
                        ),
                        variantRow(
                          number: '②',
                          text: 'Male • Child   $_examplePriceChild • 10 min',
                          parentIsLast: true,
                          isLast: true,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.info_outline,
                  size: 13,
                  color: isDark ? Colors.white38 : Colors.grey[500],
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Use the service menu above to add your own categories, services and variants.',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontStyle: FontStyle.italic,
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
  // SELECTED SALON CHIP (so the owner sees which salon is being edited)
  // ============================================
  Widget _buildSalonChip(bool isDark) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.store,
            size: 16,
            color: isDark ? Colors.white60 : Colors.grey[600],
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              _salonName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: isDark ? Colors.white : Colors.black87,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ============================================
  // SERVICE MENU SECTION (same design as the dashboard)
  // ============================================
  Widget _buildServiceMenuSection({
    required bool isDark,
    required bool isWeb,
  }) {
    const accent = Colors.green;
    final paper = isDark ? const Color(0xFF17201A) : const Color(0xFFF6FBF6);

    final horizontalMargin = isWeb ? 16.0 : 0.0;
    final horizontalPadding = isWeb ? 20.0 : 10.0;
    final cornerRadius = isWeb ? 20.0 : 0.0;

    return Container(
      margin: EdgeInsets.symmetric(horizontal: horizontalMargin, vertical: 10),
      decoration: BoxDecoration(
        color: paper,
        borderRadius: BorderRadius.circular(cornerRadius),
        border: isWeb
            ? Border.all(
                color: accent.withValues(alpha: isDark ? 0.35 : 0.25),
                width: 1.2,
              )
            : Border(
                top: BorderSide(
                  color: accent.withValues(alpha: isDark ? 0.3 : 0.2),
                  width: 1,
                ),
                bottom: BorderSide(
                  color: accent.withValues(alpha: isDark ? 0.3 : 0.2),
                  width: 1,
                ),
              ),
        boxShadow: isWeb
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
              onSaved: _handleSaved,
            ),
          ],
        ),
      ),
    );
  }

  // ============================================
  // ERROR VIEW (salon missing / not yours)
  // ============================================
  Widget _buildSalonErrorView(bool isDark) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.store_mall_directory_outlined,
              size: 56,
              color: Colors.grey[400],
            ),
            const SizedBox(height: 12),
            Text(
              _salonError ?? '',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14,
                color: isDark ? Colors.white70 : Colors.grey[700],
              ),
            ),
            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed: () {
                setState(() {
                  _isCheckingSalon = true;
                  _salonError = null;
                });
                _loadAndCheckSalon();
              },
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('Try again'),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primary,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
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
    final isWeb = context.isWeb;
    final isDark = context.isDarkMode;
    final accentColor = AppTheme.primary;
    final double padding = isWeb ? 24.0 : 0.0;

    Widget body;
    if (_isCheckingSalon) {
      body = Center(child: CircularProgressIndicator(color: accentColor));
    } else if (_salonError != null) {
      body = _buildSalonErrorView(isDark);
    } else {
      body = SingleChildScrollView(
        padding: EdgeInsets.symmetric(
          horizontal: padding,
          vertical: isWeb ? 24 : 12,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: isWeb ? 1000 : double.infinity,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_salonName.isNotEmpty) _buildSalonChip(isDark),

                // 1) Service menu (editor) first
                _buildServiceMenuSection(isDark: isDark, isWeb: isWeb),

                const SizedBox(height: 8),

                // 2) "How this works" guide below the menu
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: _buildHierarchyGuideCard(isDark),
                ),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ),
      );
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        // Tell the dashboard if something was saved
        Navigator.pop(context, _didSave);
      },
      child: Scaffold(
        backgroundColor: isDark ? const Color(0xFF121212) : Colors.grey[50],
        appBar: AppBar(
          title: Text(
            widget.barberName != null
                ? '${widget.isEditing ? 'Edit' : 'Add'} Service - ${widget.barberName}'
                : widget.isEditing
                ? 'Edit Service'
                : 'Add New Service',
            style: const TextStyle(color: Colors.white),
          ),
          backgroundColor: accentColor,
          foregroundColor: Colors.white,
          elevation: 0,
          centerTitle: isWeb,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back, color: Colors.white),
            onPressed: () => Navigator.pop(context, _didSave),
            tooltip: 'Back',
          ),
        ),
        body: SafeArea(child: body),
      ),
    );
  }
}