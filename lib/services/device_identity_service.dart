import 'dart:convert';
import 'dart:io' show Platform;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint, kIsWeb, visibleForTesting;
import 'package:flutter/services.dart';

/// 무료 체험 및 프로모션 중복 사용 방지를 위한 기기 식별 해시 제공 헬퍼.
///
/// - Android: `Settings.Secure.ANDROID_ID`를 기존 네이티브 채널(`dbros.app/today_summary`)로
///   조회한 뒤 SHA-256 해시(64자 hex)로 변환하여 반환합니다. (추가 권한 불필요)
/// - 앱 삭제·재설치·로그아웃·회원 탈퇴 후에도 동일 기기에서 일관된 해시를 유지합니다.
/// - 비-Android 환경(Web 등)에서는 안전하게 `null`을 반환합니다.
class DeviceIdentityService {
  DeviceIdentityService._();

  static const MethodChannel _channel = MethodChannel('dbros.app/today_summary');

  static String? _cachedDeviceHash;
  static bool _fetchedOnce = false;

  @visibleForTesting
  static Future<String?> Function()? deviceHashProviderForTest;

  static String get currentPlatformName {
    if (kIsWeb) return 'web';
    if (Platform.isAndroid) return 'android';
    if (Platform.isIOS) return 'ios';
    return 'other';
  }

  /// 원문 ANDROID_ID를 SHA-256 소문자 64자 hex로 해싱합니다.
  static String hashRawDeviceId(String rawId) {
    final normalized = rawId.trim().toLowerCase();
    return sha256.convert(utf8.encode('dbros_android_id:$normalized')).toString();
  }

  /// 기기 식별 SHA-256 해시를 반환합니다. (Android에서 실패 시 null)
  static Future<String?> getDeviceHash({bool forceRefresh = false}) async {
    final override = deviceHashProviderForTest;
    if (override != null) {
      return await override();
    }

    if (_fetchedOnce && !forceRefresh && _cachedDeviceHash != null) {
      return _cachedDeviceHash;
    }

    if (kIsWeb || !Platform.isAndroid) {
      _fetchedOnce = true;
      return null;
    }

    try {
      final rawId = await _channel.invokeMethod<String>('getDeviceId');
      final cleaned = rawId?.trim() ?? '';
      if (cleaned.isNotEmpty) {
        _cachedDeviceHash = hashRawDeviceId(cleaned);
        _fetchedOnce = true;
        return _cachedDeviceHash;
      }
    } catch (e) {
      debugPrint('[DeviceIdentityService] getDeviceId failed: $e');
    }

    return _cachedDeviceHash;
  }

  @visibleForTesting
  static void resetForTest() {
    _cachedDeviceHash = null;
    _fetchedOnce = false;
    deviceHashProviderForTest = null;
  }
}
