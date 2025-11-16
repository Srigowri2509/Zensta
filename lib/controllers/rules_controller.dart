import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;
import '../models/app_rule.dart';
import '../models/app_group.dart';
import '../models/schedule.dart';
import '../services/rules_store.dart';
import '../main.dart';

class RulesController extends StateNotifier<List<AppRule>> {
  final RulesStore store;
  List<AppGroup> _groups = [];

  RulesController(this.store) : super([]) {
    _init();
  }

  Future<void> _init() async {
    state = await store.readRules();
    _groups = await store.readGroups();
    // Ensure all groups have corresponding scheduled rules
    await _syncRulesFromGroups();
  }

  List<AppGroup> get groups => _groups;

  Future<void> addQuick(
    String pkg,
    String name,
    Duration d,
    String? msg,
  ) async {
    final until = DateTime.now().add(d);
    state = [
      ...state,
      AppRule.quick(
        packageName: pkg,
        appName: name,
        until: until,
        totalDuration: d,
        message: msg,
      )
    ];
    await store.writeAll(state, _groups);
    await _syncAndroidKeysForPackage(pkg);
  }

  Future<void> addScheduled(
    String pkg,
    String name,
    Schedule s,
    String? msg,
  ) async {
    final without = [...state]..removeWhere((r) => r.packageName == pkg);
    final rule = AppRule.scheduled(
      packageName: pkg,
      appName: name,
      schedule: s,
      message: msg,
    );
    state = [...without, rule];
    await store.writeAll(state, _groups);
    await scheduleHalfwayNotification(rule);
    await _syncAndroidKeysForPackage(pkg);
  }

  Future<void> upsertGroup(AppGroup g) async {
    _groups = [..._groups.where((x) => x.id != g.id), g];
    
    // Automatically create/update scheduled rules for all apps in the group
    // This ensures apps in the group will automatically lock/unlock based on the schedule
    for (final packageName in g.packages) {
      final appName = g.names[packageName] ?? packageName;
      
      // Check if there's an existing rule for this package
      final existingRuleIndex = state.indexWhere((r) => r.packageName == packageName);
      DateTime? tempUnlock;
      
      if (existingRuleIndex >= 0) {
        // Preserve temp unlock if it exists
        tempUnlock = state[existingRuleIndex].tempUnlockUntil;
      }
      
      // Create or update scheduled rule for this app with the group's schedule
      final without = [...state]..removeWhere((r) => r.packageName == packageName);
      final rule = AppRule.scheduled(
        packageName: packageName,
        appName: appName,
        schedule: g.schedule,
        message: g.customMessage,
        tempUnlockUntil: tempUnlock,
      );
      state = [...without, rule];
      
      // Schedule notification and sync Android keys
      await scheduleHalfwayNotification(rule);
      await _syncAndroidKeysForPackage(packageName);
    }
    
    await store.writeAll(state, _groups);
  }
  
  /// Sync rules from all groups to ensure apps in groups have scheduled rules
  /// This is called on initialization to ensure groups are properly converted to rules
  Future<void> _syncRulesFromGroups() async {
    final updatedRules = <AppRule>[];
    final packagesInGroups = <String>{};
    
    // For each group, ensure all apps have scheduled rules
    for (final group in _groups) {
      for (final packageName in group.packages) {
        packagesInGroups.add(packageName);
        final appName = group.names[packageName] ?? packageName;
        
        // Check if there's already a rule for this package
        final existingRuleIndex = state.indexWhere((r) => r.packageName == packageName);
        DateTime? tempUnlock;
        String? customMessage = group.customMessage;
        
        if (existingRuleIndex >= 0) {
          final existingRule = state[existingRuleIndex];
          // Preserve temp unlock if it exists
          tempUnlock = existingRule.tempUnlockUntil;
          // If existing rule has a custom message and group doesn't, preserve it
          if (customMessage == null && existingRule.customMessage != null) {
            customMessage = existingRule.customMessage;
          }
        }
        
        // Create or update scheduled rule for this app with the group's schedule
        final rule = AppRule.scheduled(
          packageName: packageName,
          appName: appName,
          schedule: group.schedule,
          message: customMessage,
          tempUnlockUntil: tempUnlock,
        );
        updatedRules.add(rule);
      }
    }
    
    // Keep rules that are not part of any group (individual scheduled/quick locks)
    for (final rule in state) {
      if (!packagesInGroups.contains(rule.packageName)) {
        updatedRules.add(rule);
      }
    }
    
    state = updatedRules;
    await store.writeAll(state, _groups);
    
    // Sync all rules to Android
    for (final rule in state) {
      await _syncAndroidKeysForPackage(rule.packageName);
    }
  }

  Future<bool> tryRemove(AppRule r) async {
    // Allow removal at any time - no restrictions
    state = [...state]..removeWhere((e) => e.packageName == r.packageName);
    await store.writeAll(state, _groups);
    await _syncAndroidKeysForPackage(r.packageName);
    return true;
  }

  /// Set a temporary unlock window for [packageName] for [duration].
  /// Implementation notes:
  /// - Do NOT change the real lock timestamp; only set tempUnlockUntil.
  /// - While tempUnlockUntil is active, we write a *past* timestamp to the lock key
  ///   so the Android service sees the app as unlocked.
  /// - Expired temp unlocks are automatically cleaned up by _syncAndroidKeysForPackage
  ///   which is called periodically by the home page sync timer.
  Future<void> setTempUnlock(String packageName, Duration duration) async {
    final tempUntil = DateTime.now().add(duration);

    // Update in-memory state: set tempUnlockUntil only
    state = state.map((rule) {
      if (rule.packageName != packageName) return rule;
      return rule.copyWith(tempUnlockUntil: tempUntil);
    }).toList();

    // Persist rules and sync Android keys
    // This will write a past timestamp to the lock key so Android allows access
    await store.writeAll(state, _groups);
    await _syncAndroidKeysForPackage(packageName);
    
    // Note: No need for Future.delayed cleanup here because:
    // 1. The periodic sync in home_page.dart calls syncAllRules() every second
    // 2. syncAllRules() calls _syncAndroidKeysForPackage for each rule
    // 3. _syncAndroidKeysForPackage automatically detects expired temp unlocks and clears them
    // This ensures locks are restored immediately when temp unlock expires
  }

  /// Reduce the active lock for [packageName] by [duration].
  /// For quick locks, subtracts the duration from the lockedUntil time.
  /// For scheduled locks, if the remaining window is <= duration, it will
  /// temporarily unlock until the window end; otherwise it will temporarily
  /// unlock for [duration].
  Future<void> reduceLockBy(String packageName, Duration duration) async {
    final now = DateTime.now();
    final updated = state.map((rule) {
      if (rule.packageName != packageName) return rule;

      if (rule.mode == LockMode.quick) {
        final until = rule.lockedUntil ?? now;
        final newUntil = until.subtract(duration);
        // If newUntil is already past, clear the quick lock (no active lock)
        if (newUntil.isBefore(now)) {
          // Convert to same quick rule but with expired until (will be cleaned by sync)
          return AppRule.quick(
            packageName: rule.packageName,
            appName: rule.appName,
            until: now,
            totalDuration: rule.totalDuration ?? const Duration(seconds: 1),
            message: rule.customMessage,
            tempUnlockUntil: rule.tempUnlockUntil,
          );
        }
        return AppRule.quick(
          packageName: rule.packageName,
          appName: rule.appName,
          until: newUntil,
          totalDuration: rule.totalDuration ?? const Duration(seconds: 1),
          message: rule.customMessage,
          tempUnlockUntil: rule.tempUnlockUntil,
        );
      } else {
        // scheduled
        final rem = rule.remaining;
        if (rem <= duration) {
          // unlock for the remainder of the window
          final tempUntil = now.add(rem);
          return rule.copyWith(tempUnlockUntil: tempUntil);
        }
        // Otherwise unlock temporarily for the requested duration
        final tempUntil = now.add(duration);
        return rule.copyWith(tempUnlockUntil: tempUntil);
      }
    }).toList();

    state = updated;
    await store.writeAll(state, _groups);
    await _syncAndroidKeysForPackage(packageName);
  }

  Future<void> scheduleHalfwayNotification(AppRule rule) async {
    if (rule.mode == LockMode.scheduled && rule.schedule != null) {
      final win = rule.schedule!.currentWindow(DateTime.now());
      if (win != null) {
        final halfway = win.start.add(win.end.difference(win.start) ~/ 2);
        await notifications.zonedSchedule(
          DateTime.now().millisecondsSinceEpoch ~/ 1000,
          'Halfway done!',
          'Halfway through your lock window for ${rule.appName}',
          tz.TZDateTime.from(halfway, tz.local),
          const NotificationDetails(
            android: AndroidNotificationDetails(
              'lock_channel',
              'Lock Notifications',
              channelDescription: 'Schedule progress.',
              importance: Importance.max,
              priority: Priority.high,
            ),
          ),
          androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
          uiLocalNotificationDateInterpretation:
              UILocalNotificationDateInterpretation.absoluteTime,
        );
      }
    }
  }

  /// Sync all rules to Android shared preferences
  /// This ensures lock states are updated when temp unlocks expire
  /// Also removes expired quick locks automatically and immediately
  Future<void> syncAllRules() async {
    final now = DateTime.now();
    
    // STEP 1: Remove expired quick locks IMMEDIATELY (before syncing anything)
    // This ensures they disappear from the list as soon as time expires
    final expiredQuickLocks = <AppRule>[];
    for (final rule in state) {
      if (rule.mode == LockMode.quick) {
        final isExpired = rule.lockedUntil == null || rule.lockedUntil!.isBefore(now);
        if (isExpired) {
          expiredQuickLocks.add(rule);
        }
      }
    }
    
    // Remove expired quick locks immediately - this updates state and removes from storage
    if (expiredQuickLocks.isNotEmpty) {
      for (final expiredRule in expiredQuickLocks) {
        await tryRemove(expiredRule);
      }
    }
    
    // STEP 2: Sync Android keys for remaining active rules only
    // (Expired quick locks are already removed, so we sync the updated state)
    for (final rule in state) {
      await _syncAndroidKeysForPackage(rule.packageName);
    }
  }

  Future<void> _syncAndroidKeysForPackage(String packageName) async {
    final sp = await SharedPreferences.getInstance();
    AppRule? found;
    for (final r in state) {
      if (r.packageName == packageName) {
        found = r;
        break;
      }
    }

    final lockKey = 'lock_$packageName';
    final msgKey = 'msg_$packageName';

    final now = DateTime.now();

    // If rule not found => remove keys
    if (found == null) {
      await sp.remove(lockKey);
      await sp.remove(msgKey);
      return;
    }

    // If temp unlock active -> set lock key to a past timestamp so Android allows access.
    if (found.tempUnlockUntil != null && found.tempUnlockUntil!.isAfter(now)) {
      final pastTimestamp = now.subtract(const Duration(days: 1)).millisecondsSinceEpoch.toString();
      await sp.setString(lockKey, pastTimestamp);
      await sp.remove(msgKey); // remove message while temporarily unlocked
      return;
    }

    // If temp unlock exists but already expired -> clear it and continue with real lock
    if (found.tempUnlockUntil != null && found.tempUnlockUntil!.isBefore(now)) {
      // Clear the expired tempUnlock in-memory and persist
      final cleared = found.copyWith(tempUnlockUntil: null);
      state = [...state.where((r) => r.packageName != packageName), cleared];
      await store.writeAll(state, _groups);
      found = cleared;
    }

    // Determine current active window end time
    int? untilMs;
    if (found.mode == LockMode.quick) {
      final until = found.lockedUntil;
      if (until != null && until.isAfter(now)) {
        untilMs = until.millisecondsSinceEpoch;
      }
    } else {
      final win = found.schedule?.currentWindow(DateTime.now());
      if (win != null) {
        untilMs = win.end.millisecondsSinceEpoch;
      }
    }

    if (untilMs != null) {
      await sp.setString(lockKey, untilMs.toString());
      final msg = found.customMessage;
      if (msg != null && msg.trim().isNotEmpty) {
        await sp.setString(msgKey, msg.trim());
      } else {
        await sp.setString(msgKey, "This app is locked. Stay focused! ✨");
      }
    } else {
      await sp.remove(lockKey);
      await sp.remove(msgKey);
    }
  }
}

final rulesProvider =
    StateNotifierProvider<RulesController, List<AppRule>>((ref) {
  return RulesController(RulesStore());
});
