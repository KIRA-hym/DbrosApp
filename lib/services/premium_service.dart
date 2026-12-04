import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:dbros_app/services/auth_service.dart';
import 'package:dbros_app/services/device_identity_service.dart';
import 'package:dbros_app/services/settings_service.dart';
import 'package:dbros_app/services/trusted_clock_service.dart';

class PremiumService {
  @visibleForTesting
  static Map<String, dynamic>? Function()? userDocProviderForTest;

  @visibleForTesting
  static bool Function()? hasAuthenticatedUserProviderForTest;

  @visibleForTesting
  static bool Function()? serverTrialUsedProviderForTest;

  @visibleForTesting
  static void resetForTest() {
    userDocProviderForTest = null;
    hasAuthenticatedUserProviderForTest = null;
    serverTrialUsedProviderForTest = null;
  }

  static Map<String, dynamic>? _currentUserDoc() {
    final override = userDocProviderForTest;
    if (override != null) return override();
    return AuthService.instance.userDoc;
  }

  static bool _hasAuthenticatedUser() {
    final override = hasAuthenticatedUserProviderForTest;
    if (override != null) return override();
    return AuthService.instance.user != null;
  }

  static bool _isTrialUsedOnServerOrDevice() {
    final override = serverTrialUsedProviderForTest;
    if (override != null) return override();
    return AuthService.instance.isTrialAlreadyUsedOnServerOrDevice;
  }

  /// 유저의 프리미엄 상태를 반환 (RevenueCat + Firebase 하이브리드, 신뢰 시각 기준)
  static bool get isPremium {
    if (SettingsService.isRevenueCatPremium) return true;

    final now = TrustedClockService.now();
    final userDoc = _currentUserDoc();
    if (userDoc != null && userDoc.containsKey('premiumUntil')) {
      final premiumUntil = userDoc['premiumUntil'];
      if (premiumUntil is Timestamp) {
        if (premiumUntil.toDate().isAfter(now)) {
          return true;
        }
      } else if (premiumUntil is DateTime) {
        if (premiumUntil.isAfter(now)) {
          return true;
        }
      }
    }

    // Fallback for settings cache if offline
    return SettingsService.isPromoPremium;
  }

  /// 무료 체험(또는 프로모션)의 만료 일시를 반환 (정식 결제 구독자인 경우 null)
  static DateTime? get promoOrTrialExpireDate {
    if (SettingsService.isRevenueCatPremium) return null;

    final now = TrustedClockService.now();
    final userDoc = _currentUserDoc();
    if (userDoc != null && userDoc.containsKey('premiumUntil')) {
      final premiumUntil = userDoc['premiumUntil'];
      if (premiumUntil is Timestamp) {
        final dt = premiumUntil.toDate();
        if (dt.isAfter(now)) return dt;
      } else if (premiumUntil is DateTime) {
        if (premiumUntil.isAfter(now)) return premiumUntil;
      }
    }

    final localMs = SettingsService.promoExpireMs;
    if (localMs > 0) {
      final dt = DateTime.fromMillisecondsSinceEpoch(localMs);
      if (dt.isAfter(now)) return dt;
    }
    return null;
  }

  /// 현재 무료 체험(또는 프로모션) 진행 중일 때 남은 일수(D-Day: 1~14 등) 반환
  static int? get remainingTrialDays {
    final expire = promoOrTrialExpireDate;
    if (expire == null) return null;
    final diffHours = expire.difference(TrustedClockService.now()).inHours;
    if (diffHours < 0) return null;
    final days = (diffHours / 24.0).ceil();
    return days < 1 ? 1 : days;
  }

  /// 현재 로그인 계정(userDoc) 자체에 14일 무료 체험 사용 이력이 있는지 여부
  static bool get hasUsedLaunchTrialOnAccount {
    final userDoc = _currentUserDoc();
    if (userDoc != null && userDoc.containsKey('usedPromotionTypes')) {
      final types = List<String>.from(userDoc['usedPromotionTypes'] ?? []);
      return types.contains('launch_trial');
    }
    return false;
  }

  /// 14일 무료 체험을 이미 사용했는지 여부 (현재 계정 + 서버 이메일/기기 해시 포함)
  static bool get hasUsedLaunchTrial {
    return hasUsedLaunchTrialOnAccount || _isTrialUsedOnServerOrDevice();
  }

  /// 현재 14일 무료 체험을 새로 시작할 수 있는 대상인지 여부
  static bool get canStartLaunchTrial {
    return !isPremium && !hasUsedLaunchTrial && _hasAuthenticatedUser();
  }

  /// 14일 무료 체험이 만료된 후 아직 종료 안내 리포트 팝업을 보지 않았는지 여부
  static bool get shouldShowTrialExpiredReport {
    return !isPremium &&
        hasUsedLaunchTrialOnAccount &&
        !SettingsService.hasShownTrialExpiredReportDialog &&
        _hasAuthenticatedUser();
  }

  /// 14일 무료 체험 시작 (Cloud Function 서버 시각 + UID/이메일/기기 해시 3중 검증)
  static Future<void> startLaunchTrial() async {
    final authUser = AuthService.instance.user;
    if (authUser == null) throw Exception("로그인이 필요합니다.");

    String? deviceHash = await DeviceIdentityService.getDeviceHash();
    if (deviceHash == null &&
        DeviceIdentityService.currentPlatformName == 'android') {
      deviceHash = await DeviceIdentityService.getDeviceHash(forceRefresh: true);
    }

    final res = await AuthService.instance.postAuthorizedFunction(
      'startLaunchTrial',
      {
        'deviceHash': ?deviceHash,
        'platform': DeviceIdentityService.currentPlatformName,
      },
    );

    final premiumUntilMs = res['premiumUntilMs'];
    if (premiumUntilMs is! int || premiumUntilMs <= 0) {
      throw Exception("무료 체험 만료 일시를 확인할 수 없습니다. 다시 시도해주세요.");
    }

    final grantedUntil = DateTime.fromMillisecondsSinceEpoch(premiumUntilMs);
    AuthService.instance.markLaunchTrialUsedLocally(grantedUntil);
    await SettingsService.setPromoPremium(true, expireAt: grantedUntil);
  }

  /// UI에서 원클릭으로 14일 무료 체험을 시작하고 피드백 스낵바를 표시하는 헬퍼
  static Future<bool> tryStartLaunchTrialWithFeedback(
    BuildContext context,
  ) async {
    if (!context.mounted) return false;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => const Center(
        child: CircularProgressIndicator(color: Color(0xFF00E676)),
      ),
    );

    try {
      await startLaunchTrial();
      if (context.mounted) {
        Navigator.of(context).pop();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              '🎉 14일 무료 체험이 시작되었습니다! 모든 프리미엄 기능을 광고 없이 무제한으로 이용하세요.',
            ),
          ),
        );
      }
      return true;
    } catch (e) {
      if (context.mounted) {
        Navigator.of(context).pop();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '오류 발생: ${e.toString().replaceAll('Exception: ', '')}',
            ),
          ),
        );
      }
      return false;
    }
  }
}
