import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

import '../services/ad_service.dart';

/// Small banner for free users. Takes no space when there is no ad.
/// Use:  bottomNavigationBar: const AdBanner(audience: AdAudience.customer),
class AdBanner extends StatefulWidget {
  const AdBanner({super.key, required this.audience, this.covered = false});

  final AdAudience audience;

  /// Used by the web version only.
  final bool covered;

  @override
  State<AdBanner> createState() => _AdBannerState();
}

class _AdBannerState extends State<AdBanner> {
  BannerAd? _ad;
  bool _loaded = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    AdService.instance.planChanged.addListener(_load);
    _load();
  }

  Future<void> _load() async {
    final service = AdService.instance;
    final request = ++_request;

    if (!service.supported || service.bannerId.isEmpty) return;
    final free = await service.isFreeUser(widget.audience);
    if (!mounted || request != _request) return;
    if (!free) {
      _remove(); // bought a plan
      return;
    }
    if (_ad != null) return; // already showing
    if (!await service.ensureReady()) return;
    if (!mounted || request != _request || _ad != null) return;

    final ad = BannerAd(
      adUnitId: service.bannerId,
      size: AdSize.banner,
      request: const AdRequest(),
      listener: BannerAdListener(
        onAdLoaded: (ad) {
          if (mounted && ad == _ad) setState(() => _loaded = true);
        },
        onAdFailedToLoad: (ad, error) {
          debugPrint('Ads: banner failed: ${error.message}');
          ad.dispose();
          if (ad == _ad) _ad = null;
        },
      ),
    );
    _ad = ad;
    await ad.load();
  }

  void _remove() {
    final ad = _ad;
    _ad = null;
    ad?.dispose();
    if (_loaded && mounted) setState(() => _loaded = false);
  }

  @override
  void dispose() {
    AdService.instance.planChanged.removeListener(_load);
    _request++;
    _ad?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ad = _ad;
    if (!_loaded || ad == null) return const SizedBox.shrink();
    return SafeArea(
      top: false,
      child: SizedBox(
        width: double.infinity,
        height: ad.size.height.toDouble(),
        child: Center(
          child: SizedBox(
            width: ad.size.width.toDouble(),
            height: ad.size.height.toDouble(),
            child: AdWidget(ad: ad),
          ),
        ),
      ),
    );
  }
}
