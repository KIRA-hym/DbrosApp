import 'dart:async';
import 'dart:convert';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'device_identity_service.dart';
import 'settings_service.dart';
import 'subscription_service.dart';
import 'trusted_clock_service.dart';

enum AuthStatus {
  uninitialized,
  authenticated,
  unauthenticated,
  banned,
}

class AuthService extends ChangeNotifier {
  static final AuthService _instance = AuthService._internal();
  static AuthService get instance => _instance;

  final FirebaseAuth _auth = FirebaseAuth.instance;
  final GoogleSignIn _googleSignIn = GoogleSignIn();
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  AuthStatus _status = AuthStatus.uninitialized;
  AuthStatus get status => _status;

  User? _user;
  User? get user => _user;
  
  Map<String, dynamic>? _userDoc;
  Map<String, dynamic>? get userDoc => _userDoc;

  bool _trialUsedOnServerOrDevice = false;
  bool get isTrialAlreadyUsedOnServerOrDevice => _trialUsedOnServerOrDevice;

  static const String _functionsBaseUrl =
      'https://us-central1-dbros-apps-7bbmw4.cloudfunctions.net';

  StreamSubscription<DocumentSnapshot>? _userDocSubscription;

  AuthService._internal() {
    // [FIX] 앱 시작 시 이미 로그인된 유저가 캐싱되어 있으면 즉시 authenticated로 초기화.
    // authStateChanges()의 첫 번째 이벤트가 null을 방출하는 동안 로그인 화면이
    // 잠깐 깜빡이는 현상(Flicker)과, 이후 spurious null 이벤트로 인해
    // _user가 null이 되면서 홈화면에서 "로그인 정보 없음"이 표시되는 버그 방지.
    final existingUser = _auth.currentUser;
    if (existingUser != null) {
      _user = existingUser;
      _status = AuthStatus.authenticated;
      unawaited(_syncUserToFirestoreBackground(existingUser));
    }
    _auth.authStateChanges().listen(_onAuthStateChanged);
  }

  Future<void> _onAuthStateChanged(User? firebaseUser) async {
    if (firebaseUser == null) {
      if (_user != null) {
        debugPrint('[AuthService] Transient null event received, keeping active user: ${_user?.uid}');
        unawaited(_verifyUserStillValid());
        return;
      }
      // [FIX] Spurious null 이벤트 방어:
      // Firebase Auth SDK가 앱 업데이트/초기화 직후 null -> User -> null 순서로
      // 이벤트를 재방출하는 경우가 있음. currentUser를 재확인하여
      // 실제 로그아웃이 아닌 경우에는 상태 전환을 무시.
      final recheck = _auth.currentUser;
      if (recheck != null) {
        // 실제로는 로그인 상태 -> spurious null 무시하고 안전하게 재동기화
        debugPrint('[AuthService] Spurious null event ignored. currentUser: ${recheck.uid}');
        _user = recheck;
        _status = AuthStatus.authenticated;
        notifyListeners();
        unawaited(_syncUserToFirestoreBackground(recheck));
        return;
      }
      // currentUser도 null이면 진짜 로그아웃
      _status = AuthStatus.unauthenticated;
      _user = null;
      _userDoc = null;
      _cancelSubscription();
      notifyListeners();
    } else {
      // Firebase Auth 확인 즉시 authenticated 상태 전환 → 홈화면 즉시 진입
      // Firestore 동기화 & banned 체크는 백그라운드로 처리
      _user = firebaseUser;
      _status = AuthStatus.authenticated;
      notifyListeners();

      // 백그라운드에서 Firestore 동기화 및 밴 여부 체크
      unawaited(_syncUserToFirestoreBackground(firebaseUser));
    }
  }

  Future<void> _verifyUserStillValid() async {
    try {
      final current = _auth.currentUser;
      if (current != null) {
        await current.reload();
        final refreshed = _auth.currentUser;
        if (refreshed != null) {
          _user = refreshed;
          _status = AuthStatus.authenticated;
          notifyListeners();
          return;
        }
      }
    } on FirebaseAuthException catch (e) {
      if (e.code == 'user-not-found' || e.code == 'user-disabled') {
        _status = AuthStatus.unauthenticated;
        _user = null;
        _userDoc = null;
        _cancelSubscription();
        notifyListeners();
      }
    } catch (e) {
      debugPrint('[AuthService] User session reload error (offline/transient): $e');
    }
  }

  Future<void> _syncUserToFirestoreBackground(User firebaseUser) async {
    unawaited(TrustedClockService.syncWithServer());
    try {
      await _syncUserToFirestore(firebaseUser);
    } catch (e) {
      debugPrint('[AuthService] Firestore sync error (non-critical): $e');
    }
    // Firestore 동기화 완료 후 밴 여부 실시간 감지 시작
    _listenToBannedStatus(firebaseUser.uid);
    // 서버/기기 기준 14일 무료 체험 사용 여부 동기화 (기존 유저 자동 백필 포함)
    unawaited(refreshTrialEligibility());
  }

  Future<void> _syncUserToFirestore(User user) async {
    final docRef = _firestore.collection('users').doc(user.uid);
    final snapshot = await docRef.get();

    if (!snapshot.exists) {
      // 신규 가입
      await docRef.set({
        'uid': user.uid,
        'email': user.email ?? '',
        'displayName': user.displayName ?? '',
        'photoURL': user.photoURL ?? '',
        'createdAt': FieldValue.serverTimestamp(),
        'lastLoginAt': FieldValue.serverTimestamp(),
        'isBanned': false,
        'isAdmin': false,
      });
      _userDoc = {
        'uid': user.uid,
        'email': user.email ?? '',
        'displayName': user.displayName ?? '',
        'photoURL': user.photoURL ?? '',
        'isBanned': false,
        'isAdmin': false,
      };
    } else {
      // 기존 유저 로그인 시간 갱신
      await docRef.update({
        'lastLoginAt': FieldValue.serverTimestamp(),
        'displayName': user.displayName ?? '', // 프로필 업데이트될 수 있으므로
        'photoURL': user.photoURL ?? '',
      });
      _userDoc = snapshot.data();
    }
  }

  void _listenToBannedStatus(String uid) {
    _cancelSubscription();
    _userDocSubscription = _firestore.collection('users').doc(uid).snapshots().listen((snapshot) {
      if (snapshot.exists) {
        _userDoc = snapshot.data();
        final isBanned = _userDoc?['isBanned'] ?? false;
        final isAdmin = _userDoc?['isAdmin'] ?? false;
        
        // Firestore의 isAdmin 값을 오너 모드와 실시간 동기화
        SettingsService.setIsOwnerMode(isAdmin);
        
        if (isBanned) {
          _status = AuthStatus.banned;
        } else {
          _status = AuthStatus.authenticated;
        }

        // 프리미엄 권한 동기화 (기기 시계 조작 방지를 위해 신뢰 시각 기준 판정)
        final premiumUntil = _userDoc?['premiumUntil'];
        if (premiumUntil != null && premiumUntil is Timestamp) {
          final expireDate = premiumUntil.toDate();
          if (expireDate.isAfter(TrustedClockService.now())) {
            SettingsService.setPromoPremium(true, expireAt: expireDate);
          } else {
            if (!isAdmin) SettingsService.setPromoPremium(false);
          }
        } else {
          if (!isAdmin) SettingsService.setPromoPremium(false);
        }

        if (user != null) {
          SubscriptionService.logIn(user!.uid);
        }

        notifyListeners();
      }
    });
  }

  /// 14일 무료 체험 시작 직후 로컬 _userDoc 캐시에도 즉시 반영하여 UI 딜레이 방지
  void markLaunchTrialUsedLocally(DateTime newPremiumUntil) {
    _trialUsedOnServerOrDevice = true;
    markPromoUsedLocally('launch_trial', newPremiumUntil);
  }

  /// 프로모션/무료 체험 적용 직후 로컬 _userDoc 캐시에 즉시 반영
  void markPromoUsedLocally(String promoType, DateTime newPremiumUntil) {
    final current = Map<String, dynamic>.from(_userDoc ?? {});
    final usedList = List<String>.from(current['usedPromotionTypes'] ?? []);
    if (!usedList.contains(promoType)) {
      usedList.add(promoType);
    }
    current['usedPromotionTypes'] = usedList;
    current['premiumUntil'] = Timestamp.fromDate(newPremiumUntil);
    _userDoc = current;
    notifyListeners();
  }

  /// 서버에서 이미 무료 체험을 사용한 계정/기기로 판정된 경우 로컬 플래그 즉시 반영
  void markTrialAlreadyUsedOnServerOrDevice() {
    if (!_trialUsedOnServerOrDevice) {
      _trialUsedOnServerOrDevice = true;
      notifyListeners();
    }
  }

  /// Firebase ID Token 인증을 포함한 Cloud Functions HTTPS POST 호출 헬퍼
  Future<Map<String, dynamic>> postAuthorizedFunction(
    String endpoint,
    Map<String, dynamic> body,
  ) async {
    if (kIsWeb) {
      throw Exception('웹 미리보기 환경에서는 지원되지 않는 기능입니다.');
    }
    final currentUser = _auth.currentUser;
    if (currentUser == null) {
      throw Exception('로그인이 필요합니다.');
    }

    Future<http.Response> sendRequest(bool forceRefreshToken) async {
      final idToken = await currentUser.getIdToken(forceRefreshToken);
      if (idToken == null || idToken.isEmpty) {
        throw Exception('로그인 인증 토큰을 확인할 수 없습니다. 다시 로그인해주세요.');
      }
      return http
          .post(
            Uri.parse('$_functionsBaseUrl/$endpoint'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $idToken',
            },
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 15));
    }

    http.Response response;
    try {
      response = await sendRequest(false);
      if (response.statusCode == 401) {
        response = await sendRequest(true);
      }
    } on TimeoutException {
      throw Exception('서버 응답 시간이 초과되었습니다. 네트워크 상태를 확인 후 다시 시도해주세요.');
    } catch (e) {
      if (e is Exception && e.toString().contains('로그인')) rethrow;
      throw Exception('네트워크 연결을 확인한 뒤 다시 시도해주세요.');
    }

    Map<String, dynamic> parsed = {};
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) {
        parsed = decoded;
      }
    } catch (_) {}

    final serverNowMs = parsed['serverNowMs'];
    if (serverNowMs is int && serverNowMs > 0) {
      unawaited(TrustedClockService.applyServerTimeMs(serverNowMs));
    }

    if (response.statusCode >= 200 &&
        response.statusCode < 300 &&
        parsed['ok'] == true) {
      return parsed;
    }

    final code = parsed['code']?.toString() ?? '';
    if (code == 'ALREADY_USED' ||
        code == 'ALREADY_USED_EMAIL' ||
        code == 'ALREADY_USED_DEVICE') {
      markTrialAlreadyUsedOnServerOrDevice();
    }

    final message = parsed['message']?.toString().trim();
    throw Exception(
      (message != null && message.isNotEmpty)
          ? message
          : '요청 처리에 실패했습니다. (HTTP ${response.statusCode})',
    );
  }

  /// 서버/기기 해시 기준 14일 무료 체험 사용 여부 조회 (기존 체험자 자동 백필 포함)
  Future<void> refreshTrialEligibility() async {
    if (kIsWeb || _auth.currentUser == null) return;
    try {
      final deviceHash = await DeviceIdentityService.getDeviceHash();
      final res = await postAuthorizedFunction('checkTrialEligibility', {
        'deviceHash': ?deviceHash,
        'platform': DeviceIdentityService.currentPlatformName,
      });
      final alreadyUsed = res['alreadyUsed'] == true;
      if (_trialUsedOnServerOrDevice != alreadyUsed) {
        _trialUsedOnServerOrDevice = alreadyUsed;
        notifyListeners();
      }
    } catch (e) {
      debugPrint('[AuthService] refreshTrialEligibility error (non-critical): $e');
    }
  }

  void _cancelSubscription() {
    _userDocSubscription?.cancel();
    _userDocSubscription = null;
  }

  Future<void> signInWithGoogle() async {
    try {
      if (kIsWeb) {
        // 웹 프리뷰 테스트용 가상 로그인 처리
        _status = AuthStatus.authenticated;
        _userDoc = {
          'uid': 'web_dummy_user',
          'email': 'test@example.com',
          'displayName': '웹 테스트 유저',
          'photoURL': '',
          'isBanned': false,
          'isAdmin': false,
        };
        notifyListeners();
        return;
      }

      final GoogleSignInAccount? googleUser = await _googleSignIn.signIn();
      if (googleUser == null) return; // 사용자가 취소함

      final GoogleSignInAuthentication googleAuth = await googleUser.authentication;
      final OAuthCredential credential = GoogleAuthProvider.credential(
        accessToken: googleAuth.accessToken,
        idToken: googleAuth.idToken,
      );

      await _auth.signInWithCredential(credential);
      // _onAuthStateChanged 에서 후속 처리 진행됨
    } catch (e) {
      debugPrint("구글 로그인 실패: $e");
      rethrow;
    }
  }

  Future<void> signOut() async {
    _cancelSubscription();
    // [FIX] 즉시 상태 초기화 후 UI 반영 → _onAuthStateChanged 비동기 의존 제거
    _user = null;
    _userDoc = null;
    _trialUsedOnServerOrDevice = false;
    _status = AuthStatus.unauthenticated;
    notifyListeners();
    await SettingsService.setIsOwnerMode(false);
    await SettingsService.setPromoPremium(false);
    await SettingsService.setHasShownTrialExpiredReportDialog(false);
    await _googleSignIn.signOut();
    await _auth.signOut();
    await SubscriptionService.logOut();
  }

  Future<void> deleteAccount() async {
    try {
      final currentUser = _auth.currentUser;
      if (currentUser != null) {
        final deviceHash = await DeviceIdentityService.getDeviceHash();
        // 서버에서 무료체험/프로모션 영구 이력 보존 후 Firestore + Firebase Auth 일괄 삭제
        await postAuthorizedFunction('deleteUserAccount', {
          'deviceHash': ?deviceHash,
          'platform': DeviceIdentityService.currentPlatformName,
        });

        // 서버 삭제 완료 후 로컬 세션 및 캐시 초기화
        await signOut();
      }
    } catch (e) {
      debugPrint("회원 탈퇴 실패: $e");
      rethrow;
    }
  }

  Future<bool> applyPromotionCode(String code) async {
    final currentUser = _auth.currentUser;
    if (currentUser == null) throw Exception("로그인이 필요합니다.");

    final trimmedCode = code.trim();
    if (trimmedCode.isEmpty) throw Exception("프로모션 코드를 입력해주세요.");

    String? deviceHash = await DeviceIdentityService.getDeviceHash();
    if (deviceHash == null &&
        DeviceIdentityService.currentPlatformName == 'android') {
      deviceHash = await DeviceIdentityService.getDeviceHash(forceRefresh: true);
    }

    final res = await postAuthorizedFunction('applyPromotionCode', {
      'code': trimmedCode,
      'deviceHash': ?deviceHash,
      'platform': DeviceIdentityService.currentPlatformName,
    });

    final premiumUntilMs = res['premiumUntilMs'];
    final promoType = res['promoType']?.toString() ?? '미지정';
    if (premiumUntilMs is int && premiumUntilMs > 0) {
      final expireDate = DateTime.fromMillisecondsSinceEpoch(premiumUntilMs);
      if (promoType == 'launch_trial') {
        markLaunchTrialUsedLocally(expireDate);
      } else {
        markPromoUsedLocally(promoType, expireDate);
      }
      await SettingsService.setPromoPremium(true, expireAt: expireDate);
    }
    return true;
  }
}
