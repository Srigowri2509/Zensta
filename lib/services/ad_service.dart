
import 'dart:async';
import 'dart:io';
import 'package:google_mobile_ads/google_mobile_ads.dart';

class AdService {
  static final AdService _instance = AdService._internal();
  factory AdService() => _instance;
  AdService._internal();

  RewardedAd? _rewardedAd;
  bool _isRewardedAdReady = false;
  LoadAdError? _lastLoadError;

  // Ad Unit IDs - Production
  String get rewardedAdUnitId {
    if (Platform.isAndroid) {
      return 'ca-app-pub-6034518904177644/7479318191'; // Your Android Rewarded Ad Unit ID
    } else if (Platform.isIOS) {
      return 'ca-app-pub-6034518904177644/7479318191'; // Use same or create iOS unit
    }
    return '';
  }

  /// Load Rewarded Ad
  Future<void> loadRewardedAd() async {
    await RewardedAd.load(
      adUnitId: rewardedAdUnitId,
      request: const AdRequest(),
      rewardedAdLoadCallback: RewardedAdLoadCallback(
        onAdLoaded: (ad) {
          _rewardedAd = ad;
          _isRewardedAdReady = true;
          _lastLoadError = null;
          
          ad.fullScreenContentCallback = FullScreenContentCallback(
            onAdDismissedFullScreenContent: (ad) {
              ad.dispose();
              _rewardedAd = null;
              _isRewardedAdReady = false;
              loadRewardedAd(); // Preload next ad
            },
            onAdFailedToShowFullScreenContent: (ad, error) {
              ad.dispose();
              _rewardedAd = null;
              _isRewardedAdReady = false;
              print('AdMob: Failed to show rewarded ad: ${error.message}');
            },
          );
        },
        onAdFailedToLoad: (error) {
          _rewardedAd = null;
          _isRewardedAdReady = false;
          _lastLoadError = error;
          print('AdMob: Failed to load rewarded ad: ${error.code} - ${error.message}');
        },
      ),
    );
  }

  /// Show Rewarded Ad
  /// Returns true if user watched the full ad and earned the reward
  /// Returns false if ad was dismissed before completion or failed to show
  Future<bool> showRewardedAd() async {
    if (!_isRewardedAdReady || _rewardedAd == null) {
      print('AdMob: Ad not ready, loading...');
      await loadRewardedAd();
      // After loading, check if it's ready
      if (!_isRewardedAdReady || _rewardedAd == null) {
        return false;
      }
    }

    // Use Completer to properly wait for the reward callback
    final completer = Completer<bool>();
    final ad = _rewardedAd!;
    bool rewardEarned = false;
    
    // Store references to original callbacks to preserve cleanup behavior
    final originalOnDismissed = ad.fullScreenContentCallback?.onAdDismissedFullScreenContent;
    final originalOnFailed = ad.fullScreenContentCallback?.onAdFailedToShowFullScreenContent;
    final originalOnShowed = ad.fullScreenContentCallback?.onAdShowedFullScreenContent;

    // Override the full screen callback to track dismissal and reward
    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (ad) {
        // Ad was dismissed - complete completer with reward status
        if (!completer.isCompleted) {
          completer.complete(rewardEarned);
        }
        // Execute original dismissal callback to preserve cleanup behavior
        if (originalOnDismissed != null) {
          originalOnDismissed(ad);
        }
      },
      onAdFailedToShowFullScreenContent: (ad, error) {
        // Ad failed to show
        if (!completer.isCompleted) {
          completer.complete(false);
        }
        // Execute original failed callback
        if (originalOnFailed != null) {
          originalOnFailed(ad, error);
        }
      },
      onAdShowedFullScreenContent: (ad) {
        // Execute original showed callback
        if (originalOnShowed != null) {
          originalOnShowed(ad);
        }
      },
    );

    ad.show(
      onUserEarnedReward: (ad, reward) {
        // User watched the full ad and earned the reward
        // Mark as earned, but wait for dismissal callback to complete
        rewardEarned = true;
      },
    );

    // Wait for the ad to be dismissed and check if reward was earned
    // The ad dismisses when user closes it or completes watching
    final earned = await completer.future.timeout(
      const Duration(minutes: 5),
      onTimeout: () {
        // If timeout occurs, assume ad wasn't completed
        if (!completer.isCompleted) {
          completer.complete(false);
        }
        return false;
      },
    ).catchError((error) {
      print('AdMob: Error showing ad: $error');
      if (!completer.isCompleted) {
        completer.complete(false);
      }
      return false;
    });

    return earned;
  }

  bool get isRewardedAdReady => _isRewardedAdReady;
  LoadAdError? get lastLoadError => _lastLoadError;

  void dispose() {
    _rewardedAd?.dispose();
  }
}