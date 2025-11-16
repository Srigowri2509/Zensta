import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tz;
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'dart:io';
import 'package:flutter/services.dart';

import 'ui/theme.dart';
import 'ui/pages/setup_page.dart';
import 'ui/pages/root_nav.dart';
import 'services/usage_tracking_service.dart';
import 'services/ad_service.dart';

/// Global Notification Plugin
final FlutterLocalNotificationsPlugin notifications = FlutterLocalNotificationsPlugin();

/// Initialize Notifications
Future<void> _initNotifications() async {
  tz.initializeTimeZones();
  const android = AndroidInitializationSettings('@mipmap/ic_launcher');
  final iOS = DarwinInitializationSettings();
  final settings = InitializationSettings(android: android, iOS: iOS);
  await notifications.initialize(settings);
}

/// Initialize Mobile Ads
Future<void> _initAds() async {
  await MobileAds.instance.initialize();
  // Preload rewarded ad
  await AdService().loadRewardedAd();
}

/// Initialize Usage Tracking
Future<void> _initUsageTracking() async {
  final service = UsageTrackingService();
  // Cleanup old data on startup
  await service.cleanupOldData();
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Skip certain native plugin initializations on web where they are not
  // supported. Initializing them on unsupported platforms can throw and
  // prevent the app from starting (blank screen in web builds).
  if (!kIsWeb) {
    await _initNotifications();
    await _initAds();
    await _initUsageTracking();
  }

  runApp(const ProviderScope(child: ZenstaApp()));
}

class ZenstaApp extends StatelessWidget {
  const ZenstaApp({super.key});
  
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Zensta',
      theme: zenTheme(),
      home: const PermissionGate(),
      debugShowCheckedModeBanner: false,
    );
  }
}

/// Widget that checks permissions first, then shows the appropriate page
class PermissionGate extends StatefulWidget {
  const PermissionGate({super.key});

  @override
  State<PermissionGate> createState() => _PermissionGateState();
}

class _PermissionGateState extends State<PermissionGate> {
  static const MethodChannel _channel = MethodChannel('zensta/permissions');
  bool _isChecking = true;
  bool _allGranted = false;

  Future<bool> _canDrawOverlays() async {
    if (!Platform.isAndroid) return true;
    try {
      final res = await _channel.invokeMethod<bool>('canDrawOverlays');
      return res == true;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> _hasUsageAccess() async {
    if (!Platform.isAndroid) return true;
    try {
      final res = await _channel.invokeMethod<bool>('hasUsageAccess');
      return res == true;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> _isAccessibilityEnabled() async {
    if (!Platform.isAndroid) return true;
    try {
      final res = await _channel.invokeMethod<bool>('isAccessibilityServiceEnabled');
      return res == true;
    } on PlatformException {
      return false;
    }
  }

  Future<void> _checkPermissions() async {
    final overlay = await _canDrawOverlays();
    final usage = await _hasUsageAccess();
    final acc = await _isAccessibilityEnabled();
    final allGranted = overlay && usage && acc;
    
    if (mounted) {
      setState(() {
        _allGranted = allGranted;
        _isChecking = false;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _checkPermissions();
  }

  @override
  Widget build(BuildContext context) {
    // Show loading screen while checking
    if (_isChecking) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        body: const Center(
          child: CircularProgressIndicator(),
        ),
      );
    }
    
    // Show appropriate page based on permission status
    return _allGranted ? const RootNav() : const SetupPage();
  }
}