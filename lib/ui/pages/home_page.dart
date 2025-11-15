import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'dart:async';
import 'package:google_fonts/google_fonts.dart';
import '../../controllers/rules_controller.dart';
import '../../models/app_rule.dart';
import '../../services/ad_service.dart';
import '../../services/usage_tracking_service.dart';
import '../theme.dart';
import '../widgets/lock_card.dart';
import '../widgets/group_card.dart';
import '../widgets/fab_add.dart';

class HomePage extends ConsumerStatefulWidget {
  const HomePage({super.key});

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage> with WidgetsBindingObserver {
  final AdService _adService = AdService();
  Timer? _ticker;
  Timer? _syncTicker;
  final Map<String, bool> _previousUnlockStates = {}; // Track previous unlock states

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _adService.loadRewardedAd();
    // Start a periodic timer to update UI clocks/progress in real-time.
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      // Rebuild the page to update remaining/progress displays.
      setState(() {});
      // Check for unlock state changes and show snackbars
      _checkUnlockStateChanges();
    });
    // Sync lock state every 1 second to ensure temp unlocks expire properly and re-lock immediately
    // This ensures the app locks as soon as the temp unlock time expires
    _syncTicker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      _syncLockStates();
    });
  }

  void _checkUnlockStateChanges() {
    final rules = ref.read(rulesProvider);
    final messenger = ScaffoldMessenger.of(context);
    
    for (final rule in rules) {
      final wasUnlocked = _previousUnlockStates[rule.packageName] ?? false;
      final isUnlocked = rule.tempUnlockUntil != null && 
                         rule.tempUnlockUntil!.isAfter(DateTime.now());
      
      // Check if unlock state changed
      if (isUnlocked != wasUnlocked) {
        _previousUnlockStates[rule.packageName] = isUnlocked;
        
        if (isUnlocked && rule.tempUnlockUntil != null) {
          // App just got unlocked
          final remaining = rule.tempUnlockUntil!.difference(DateTime.now());
          final minutes = remaining.inMinutes;
          messenger.showSnackBar(
            SnackBar(
              content: Text(
                "✅ ${rule.appName} unlocked for $minutes minute${minutes > 1 ? 's' : ''}!",
              ),
              backgroundColor: AppColors.mint,
              duration: const Duration(seconds: 3),
              behavior: SnackBarBehavior.floating,
              margin: const EdgeInsets.all(16),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          );
        } else if (!isUnlocked && wasUnlocked) {
          // App just got locked again
          final remaining = rule.remaining;
          final minutes = remaining.inMinutes;
          if (minutes > 0) {
            messenger.showSnackBar(
              SnackBar(
                content: Text(
                  "🔒 ${rule.appName} locked again. Remaining: $minutes minute${minutes > 1 ? 's' : ''}",
                ),
                backgroundColor: AppColors.accent,
                duration: const Duration(seconds: 3),
                behavior: SnackBarBehavior.floating,
                margin: const EdgeInsets.all(16),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            );
          }
        }
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    // When app comes to foreground, immediately sync lock states
    // This ensures temp unlock expiration is checked immediately
    if (state == AppLifecycleState.resumed) {
      _syncLockStates();
    }
  }

  void _syncLockStates() {
    // Sync all rules to ensure Android keys are updated when temp unlocks expire
    // This is called periodically to ensure locks are re-enabled when temp unlocks expire
    ref.read(rulesProvider.notifier).syncAllRules();
  }

  @override
  Widget build(BuildContext context) {
    final allRules = ref.watch(rulesProvider);
    final groups = ref.read(rulesProvider.notifier).groups;
    final now = DateTime.now();

    // Filter out expired quick locks - only show active locks and scheduled locks
    // Note: Expired quick locks are automatically removed by syncAllRules() which runs every second
    final activeRules = allRules.where((rule) {
      // Keep scheduled locks (they'll be active again based on schedule)
      if (rule.mode == LockMode.scheduled) return true;
      
      // For quick locks, only show if they're still active (not expired)
      if (rule.mode == LockMode.quick) {
        // Hide expired quick locks - they'll be removed from state by syncAllRules()
        return rule.lockedUntil != null && rule.lockedUntil!.isAfter(now);
      }
      
      return true;
    }).toList();

    return Scaffold(
      appBar: AppBar(title: const Text("Zensta")),
      body: ListView(
        children: [
          const SizedBox(height: 10),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: _HeaderHero(),
          ),
          const SizedBox(height: 8),
          if (activeRules.isNotEmpty)
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: _DailyStatsWidget(),
            ),
          if (activeRules.isEmpty)
            const _EmptyState()
          else
            ...activeRules.map((r) => LockCard(
                  rule: r,
                  onWatchAd: () => _handleWatchAd(r.packageName),
                )),
          if (groups.isNotEmpty) ...[
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 6),
              child: Text(
                "Groups",
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            ...groups.map((g) => GroupCard(group: g)),
          ],
          const SizedBox(height: 100),
        ],
      ),
      floatingActionButton: const FabAdd(),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker?.cancel();
    _syncTicker?.cancel();
    super.dispose();
  }

  Future<void> _handleWatchAd(String packageName) async {
    // Capture the messenger early to avoid using `context` after awaits.
    final messenger = ScaffoldMessenger.of(context);
    
    // Show unlock duration picker first
    final duration = await showDialog<Duration>(
      context: context,
      builder: (_) => const _UnlockDurationDialog(),
    );

    if (duration == null || !mounted) return;

    // Calculate number of ads needed (10 minutes per ad)
    final adCount = (duration.inMinutes / 10).ceil();
    
    if (!_adService.isRewardedAdReady) {
      messenger.showSnackBar(
        const SnackBar(content: Text("Ad is still loading. Please try again.")),
      );
      await _adService.loadRewardedAd();
      return;
    }

    // Show progress dialog for multiple ads
    int adsWatched = 0;

    for (int i = 0; i < adCount; i++) {
      if (!mounted) return;

      // Show progress if multiple ads
      if (adCount > 1 && i > 0) {
        messenger.showSnackBar(
          SnackBar(
            content: Text("Watching ad ${i + 1} of $adCount..."),
            duration: const Duration(seconds: 2),
          ),
        );
        // Wait a bit before showing next ad
        await Future.delayed(const Duration(seconds: 1));
      }

      if (!_adService.isRewardedAdReady) {
        messenger.showSnackBar(
          const SnackBar(content: Text("Ad is loading. Please wait...")),
        );
        await _adService.loadRewardedAd();
        if (!mounted) return;
      }

      final earned = await _adService.showRewardedAd();
      
      if (!mounted) return;

      if (earned) {
        adsWatched++;
        // Preload next ad if there are more to watch
        if (i < adCount - 1) {
          _adService.loadRewardedAd();
        }
      } else {
        // User didn't watch the ad fully
        messenger.showSnackBar(
          const SnackBar(
            content: Text("You must watch the full ad to unlock"),
            duration: Duration(seconds: 3),
          ),
        );
        return;
      }
    }

    // All ads watched successfully
    if (adsWatched == adCount && mounted) {
      // Unlock for the full requested duration
      await ref.read(rulesProvider.notifier).setTempUnlock(packageName, duration);
      
      // Refresh the UI
      setState(() {});
      
      // Get app name for better message
      final rules = ref.read(rulesProvider);
      final appName = rules.firstWhere(
        (r) => r.packageName == packageName,
        orElse: () => throw StateError('App not found'),
      ).appName;
      
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            "✅ $appName unlocked for ${duration.inMinutes} minute${duration.inMinutes > 1 ? 's' : ''}! Wait 1 second, then try opening it. 🎉\n"
            "Watched $adCount ad${adCount > 1 ? 's' : ''}",
          ),
          backgroundColor: AppColors.mint,
          duration: const Duration(seconds: 6),
          behavior: SnackBarBehavior.floating,
          margin: const EdgeInsets.all(16),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      );
    }

    // Preload next ad for future use
    _adService.loadRewardedAd(    );
  }
}

class _DailyStatsWidget extends ConsumerStatefulWidget {
  const _DailyStatsWidget();

  @override
  ConsumerState<_DailyStatsWidget> createState() => _DailyStatsWidgetState();
}

class _DailyStatsWidgetState extends ConsumerState<_DailyStatsWidget> {
  Map<String, Duration>? _dailyLockedTimes;

  @override
  void initState() {
    super.initState();
    _loadStats();
  }

  Future<void> _loadStats() async {
    final service = UsageTrackingService();
    final history = await service.getUsageHistory(days: 7);
    
    final Map<String, Duration> dailyTimes = {};
    
    for (final record in history) {
      if (record.hadActiveLocks) {
        final total = record.appUsageTimes.values.fold<Duration>(
          Duration.zero,
          (sum, duration) => sum + duration,
        );
        final dayKey = _formatDate(record.date);
        dailyTimes[dayKey] = total;
      }
    }
    
    if (mounted) {
      setState(() {
        _dailyLockedTimes = dailyTimes;
      });
    }
  }

  String _formatDate(DateTime date) {
    final today = DateTime.now();
    final difference = today.difference(date).inDays;
    
    if (difference == 0) return 'Today';
    if (difference == 1) return 'Yesterday';
    if (difference < 7) {
      const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
      return weekdays[date.weekday % 7];
    }
    return '${date.month}/${date.day}';
  }

  String _formatDuration(Duration duration) {
    final hours = duration.inHours;
    final minutes = duration.inMinutes % 60;
    
    if (hours > 0) {
      return '${hours}h ${minutes}m';
    }
    return '${minutes}m';
  }

  @override
  Widget build(BuildContext context) {
    if (_dailyLockedTimes == null || _dailyLockedTimes!.isEmpty) {
      return const SizedBox.shrink();
    }

    final entries = _dailyLockedTimes!.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(16),
        boxShadow: const [
          BoxShadow(
            color: Colors.black12,
            blurRadius: 8,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.bar_chart, color: AppColors.accent, size: 20),
              const SizedBox(width: 8),
              Text(
                'Locked Time by Day',
                style: GoogleFonts.poppins(
                  fontWeight: FontWeight.w700,
                  fontSize: 16,
                  color: AppColors.ink,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ...entries.map((entry) {
            final hours = entry.value.inHours;
            final minutes = entry.value.inMinutes % 60;
            final hoursText = hours > 0 ? '$hours hour${hours > 1 ? 's' : ''}' : '';
            final minutesText = minutes > 0 ? '$minutes minute${minutes > 1 ? 's' : ''}' : '';
            final timeText = hours > 0 
                ? (minutes > 0 ? '$hoursText $minutesText' : hoursText)
                : minutesText;
            
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    entry.key,
                    style: GoogleFonts.poppins(
                      fontSize: 14,
                      color: AppColors.ink.withValues(alpha: 179),
                    ),
                  ),
                  Text(
                    timeText,
                    style: GoogleFonts.poppins(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: AppColors.accent,
                    ),
                  ),
                ],
              ),
            );
          }).toList(),
        ],
      ),
    );
  }
}

class _HeaderHero extends StatelessWidget {
  const _HeaderHero();

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 0, vertical: 8),
      decoration: BoxDecoration(
        boxShadow: const [
          BoxShadow(
            color: Colors.black12,
            blurRadius: 18,
            offset: Offset(0, 8),
          )
        ],
        borderRadius: BorderRadius.circular(26),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(26),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(26),
            gradient: const LinearGradient(
              colors: [
                Color(0xFFFFF1EA),
                Color(0xFFEFD6CD),
                Color(0xFFF4F1DE),
              ],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          padding: const EdgeInsets.all(18),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.mint.withValues(alpha: 51),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.lock_clock, color: AppColors.ink),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      "Stay in flow",
                      style: GoogleFonts.poppins(
                        fontWeight: FontWeight.w700,
                        fontSize: 18,
                        color: AppColors.ink,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      "Lock distracting apps with timers or schedules. Watch ads for early access ✨",
                      style: GoogleFonts.poppins(
                        color: AppColors.ink.withValues(alpha: 191),
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(24.0),
      child: Column(
        children: [
          const SizedBox(height: 24),
          const Icon(
            Icons.self_improvement,
            color: AppColors.accent,
            size: 42,
          ),
          const SizedBox(height: 8),
          Text(
            "Nothing locked yet",
            style: GoogleFonts.poppins(
              fontWeight: FontWeight.w600,
              color: AppColors.ink,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            "Tap + to choose an app and set a timer or schedule.",
            textAlign: TextAlign.center,
            style: GoogleFonts.poppins(
              color: AppColors.ink.withValues(alpha: 179),
            ),
          ),
        ],
      ),
    );
  }
}

class _UnlockDurationDialog extends StatefulWidget {
  const _UnlockDurationDialog();

  @override
  State<_UnlockDurationDialog> createState() => _UnlockDurationDialogState();
}

class _UnlockDurationDialogState extends State<_UnlockDurationDialog> {
  Duration selected = const Duration(minutes: 10);

  int _getAdCount(Duration duration) => (duration.inMinutes / 10).ceil();

  @override
  Widget build(BuildContext context) {
    final adCount = _getAdCount(selected);
    return AlertDialog(
      title: const Text("Unlock Duration"),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text("How long do you want to unlock the app?"),
          const SizedBox(height: 8),
          Text(
            "You'll need to watch $adCount ad${adCount > 1 ? 's' : ''} (10 min per ad)",
            style: TextStyle(
              fontSize: 12,
              color: AppColors.ink.withValues(alpha: 150),
              fontStyle: FontStyle.italic,
            ),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _durationChip(const Duration(minutes: 10)),
              _durationChip(const Duration(minutes: 20)),
              _durationChip(const Duration(minutes: 30)),
              _durationChip(const Duration(minutes: 60)),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text("Cancel"),
        ),
        ElevatedButton(
          onPressed: () => Navigator.pop(context, selected),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.accent,
          ),
          child: Text(
            "Watch $adCount Ad${adCount > 1 ? 's' : ''}",
            style: const TextStyle(color: Colors.white),
          ),
        ),
      ],
    );
  }

  Widget _durationChip(Duration d) {
    final adCount = _getAdCount(d);
    return ChoiceChip(
      label: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text("${d.inMinutes} min"),
          Text(
            "$adCount ad${adCount > 1 ? 's' : ''}",
            style: const TextStyle(fontSize: 10),
          ),
        ],
      ),
      selected: selected == d,
      onSelected: (_) => setState(() => selected = d),
      selectedColor: AppColors.chipBg,
    );
  }
}