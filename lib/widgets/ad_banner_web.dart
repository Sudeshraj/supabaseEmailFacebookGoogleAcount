import 'package:flutter/material.dart';

import '../services/ad_service.dart';

/// Web: takes no space.
class AdBanner extends StatelessWidget {
  const AdBanner({super.key, required this.audience});

  final AdAudience audience;

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
