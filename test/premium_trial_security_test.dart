import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:dbros_app/services/device_identity_service.dart';
import 'package:dbros_app/services/premium_service.dart';
import 'package:dbros_app/services/settings_service.dart';
import 'package:dbros_app/services/trusted_clock_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> initTestEnv({
    required DateTime serverNow,
    Map<String, Object> initialPrefs = const {},
  }) async {
    TrustedClockService.resetForTest();
    PremiumService.resetForTest();
    DeviceIdentityService.resetForTest();
    SharedPreferences.setMockInitialValues(initialPrefs);
    await TrustedClockService.init();
    await TrustedClockService.applyServerTimeMs(
      serverNow.millisecondsSinceEpoch,
    );
    await SettingsService.init();
  }

  tearDown(() {
    TrustedClockService.resetForTest();
    PremiumService.resetForTest();
    DeviceIdentityService.resetForTest();
  });

  group('DeviceIdentityService 해시 생성', () {
    test('원문 ANDROID_ID 공백·대소문자 정규화 후 64자 SHA-256 hex 생성', () {
      final h1 = DeviceIdentityService.hashRawDeviceId('A1B2C3D4E5F60708');
      final h2 = DeviceIdentityService.hashRawDeviceId('  a1b2c3d4e5f60708 \n');
      final h3 = DeviceIdentityService.hashRawDeviceId('different_device_id');

      expect(h1, equals(h2));
      expect(h1, isNot(equals(h3)));
      expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(h1), isTrue);
    });
  });

  group('PremiumService 14일 무료체험 중복·시계조작 방어', () {
    test('신규 계정 + 미사용 기기에서는 무료체험 시작 가능', () async {
      final now = DateTime.utc(2026, 12, 4, 4, 0, 0);
      await initTestEnv(serverNow: now);

      PremiumService.hasAuthenticatedUserProviderForTest = () => true;
      PremiumService.userDocProviderForTest = () => {'uid': 'u1'};
      PremiumService.serverTrialUsedProviderForTest = () => false;

      expect(PremiumService.isPremium, isFalse);
      expect(PremiumService.hasUsedLaunchTrial, isFalse);
      expect(PremiumService.canStartLaunchTrial, isTrue);
      expect(PremiumService.shouldShowTrialExpiredReport, isFalse);
    });

    test('탈퇴 후 재가입 또는 부계정 로그인 시 서버/기기 이력이 있으면 무료체험 차단 및 오팝업 방지', () async {
      final now = DateTime.utc(2026, 12, 4, 4, 0, 0);
      await initTestEnv(serverNow: now);

      PremiumService.hasAuthenticatedUserProviderForTest = () => true;
      // 신규 UID라 userDoc에는 usedPromotionTypes가 없지만, 서버에서 이메일/기기 해시 일치 판정
      PremiumService.userDocProviderForTest = () => {'uid': 'new_uid_2'};
      PremiumService.serverTrialUsedProviderForTest = () => true;

      expect(PremiumService.hasUsedLaunchTrialOnAccount, isFalse);
      expect(PremiumService.hasUsedLaunchTrial, isTrue);
      expect(PremiumService.canStartLaunchTrial, isFalse);
      // 이 계정 자체가 체험을 만료한 게 아니므로 "무료 체험이 종료되었습니다" 팝업은 뜨지 않아야 함
      expect(PremiumService.shouldShowTrialExpiredReport, isFalse);
    });

    test('신뢰 서버 시각 기준으로 만료된 체험은 기기 시계와 무관하게 즉시 비활성화', () async {
      // 실제 서버 시각은 2026-12-20, 체험 만료는 2026-12-18 (이미 2일 지남)
      final serverNow = DateTime.utc(2026, 12, 20, 4, 0, 0);
      final expiredAt = DateTime.utc(2026, 12, 18, 4, 0, 0);
      await initTestEnv(serverNow: serverNow);
      await SettingsService.setPromoPremium(true, expireAt: expiredAt);

      PremiumService.hasAuthenticatedUserProviderForTest = () => true;
      PremiumService.userDocProviderForTest = () => {
        'uid': 'u1',
        'premiumUntil': Timestamp.fromDate(expiredAt),
        'usedPromotionTypes': ['launch_trial'],
      };
      PremiumService.serverTrialUsedProviderForTest = () => true;

      expect(PremiumService.isPremium, isFalse);
      expect(PremiumService.promoOrTrialExpireDate, isNull);
      expect(PremiumService.remainingTrialDays, isNull);
      expect(PremiumService.canStartLaunchTrial, isFalse);
      expect(PremiumService.shouldShowTrialExpiredReport, isTrue);
    });

    test('신뢰 서버 시각 기준으로 유효한 14일 체험은 정상 프리미엄 및 D-Day 반환', () async {
      final serverNow = DateTime.utc(2026, 12, 4, 4, 0, 0);
      final expireAt = serverNow.add(const Duration(days: 14));
      await initTestEnv(serverNow: serverNow);
      await SettingsService.setPromoPremium(true, expireAt: expireAt);

      PremiumService.hasAuthenticatedUserProviderForTest = () => true;
      PremiumService.userDocProviderForTest = () => {
        'uid': 'u1',
        'premiumUntil': Timestamp.fromDate(expireAt),
        'usedPromotionTypes': ['launch_trial'],
      };
      PremiumService.serverTrialUsedProviderForTest = () => true;

      expect(PremiumService.isPremium, isTrue);
      expect(PremiumService.remainingTrialDays, equals(14));
      expect(PremiumService.canStartLaunchTrial, isFalse);
      expect(PremiumService.shouldShowTrialExpiredReport, isFalse);
    });
  });
}
