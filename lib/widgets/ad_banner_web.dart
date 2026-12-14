import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/material.dart';
import 'package:web/web.dart' as web;

import '../services/ad_service_web.dart';

/// AdSense banner for free users (web). Takes no space otherwise.
/// The AdSense script is loaded only when a free user needs it.
class AdBanner extends StatefulWidget {
  const AdBanner({super.key, required this.audience, this.covered = false});

  final AdAudience audience;

  /// true while something (drawer) is drawn over the banner: an HTML ad
  /// would still receive the clicks, so it is hidden.
  final bool covered;

  @override
  State<AdBanner> createState() => _AdBannerState();
}

class _AdBannerState extends State<AdBanner> {
  static bool _scriptAdded = false;

  bool _free = false;
  int _request = 0;
  int? _width;
  web.HTMLElement? _box;
  bool _hidden = false;

  @override
  void initState() {
    super.initState();
    AdService.instance.planChanged.addListener(_load);
    _load();
  }

  Future<void> _load() async {
    final service = AdService.instance;
    final request = ++_request;
    if (!service.supported) return;
    final free = await service.isFreeUser(widget.audience);
    if (!mounted || request != _request) return;
    if (free) _addScript();
    if (!free) _box = null;
    setState(() => _free = free);
  }

  void _addScript() {
    if (_scriptAdded) return;
    _scriptAdded = true;
    final script = web.HTMLScriptElement()
      ..async = true
      ..crossOrigin = 'anonymous'
      ..src =
          'https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js'
          '?client=${AdService.clientId}';
    web.document.head!.append(script);
  }

  void _onCreated(Object element) {
    final box = element as web.HTMLElement;
    _box = box;
    box.style
      ..display = 'flex'
      ..justifyContent = 'center'
      ..visibility = _hidden ? 'hidden' : 'visible';

    final ins = web.document.createElement('ins') as web.HTMLElement
      ..className = 'adsbygoogle';
    ins.style
      ..display = 'inline-block'
      ..width = '${_width}px'
      ..height = '${_width == 728 ? 90 : 50}px';
    ins.setAttribute('data-ad-client', AdService.clientId);
    ins.setAttribute('data-ad-slot', AdService.slotId);
    box.append(ins);

    _fill(box);
  }

  /// AdSense needs the element to be on the page before the request.
  Future<void> _fill(web.HTMLElement box) async {
    for (var i = 0; i < 50 && !box.isConnected; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (!box.isConnected) return;
    try {
      final window = web.window as JSObject;
      var queue = window.getProperty<JSAny?>('adsbygoogle'.toJS);
      if (queue == null || queue.isUndefinedOrNull) {
        queue = <JSAny>[].toJS;
        window.setProperty('adsbygoogle'.toJS, queue);
      }
      (queue as JSObject).callMethod<JSAny?>('push'.toJS, JSObject());
    } catch (e) {
      debugPrint('Ads: $e');
    }
  }

  @override
  void dispose() {
    AdService.instance.planChanged.removeListener(_load);
    _request++;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_free) return const SizedBox.shrink();

    // hidden under a dialog or the drawer
    _hidden = widget.covered || !(ModalRoute.of(context)?.isCurrent ?? true);
    _box?.style.visibility = _hidden ? 'hidden' : 'visible';
    _width ??= MediaQuery.sizeOf(context).width >= 760 ? 728 : 320;

    return SafeArea(
      top: false,
      child: SizedBox(
        width: double.infinity,
        height: _width == 728 ? 90 : 50,
        child: HtmlElementView.fromTagName(
          tagName: 'div',
          onElementCreated: _onCreated,
        ),
      ),
    );
  }
}
