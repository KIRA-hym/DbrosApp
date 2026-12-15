import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:geocoding/geocoding.dart';

import '../data/repositories/address_repository.dart';
import 'address_normalize.dart';

class GeocodingUtils {
  static bool _localeInitialized = false;

  /// 행정동 중심 좌표 메모리 캐시 (중복 지오코더 호출 방지, 최대 200건)
  static final Map<String, Location> _dongAnchorCache = <String, Location>{};
  static const int _maxAnchorCacheSize = 200;

  /// 상세 주소 좌표가 소속 행정동 중심 좌표에서 벗어날 수 있는 최대 허용 반경 (km)
  /// 읍·면·리 등 광역 면적 기준 (특별시·광역시 동/가 단위는 [maxMetroDongDetailAnchorDistanceKm] 적용)
  static const double maxDetailAnchorDistanceKm = 5.0;

  /// 특별시·광역시 도심 행정동(동·가) 상세 주소 이탈 허용 반경 (km)
  /// 예: 강남구 논현동 ↔ 서초구 방배/서초동·용산구 한남동 등 인접 구 튐 차단
  static const double maxMetroDongDetailAnchorDistanceKm = 2.5;

  /// 조건부 GPS 타이브레이커 허용 반경 (km) — 갤러리 재캡처 오판 방지
  static const double gpsTieBreakerRadiusKm = 3.0;

  @visibleForTesting
  static Future<List<Location>> Function(String address)?
      locationFromAddressOverride;

  @visibleForTesting
  static Future<List<String>> Function(String query)? addressSearchOverride;

  @visibleForTesting
  static void resetForTest() {
    locationFromAddressOverride = null;
    addressSearchOverride = null;
    _dongAnchorCache.clear();
    _localeInitialized = false;
  }

  static final RegExp _sidoPrefixRe = RegExp(
    r'^(?:대한민국\s+)?(?:서울(?:특별시|시)?|부산(?:광역시|시)?|대구(?:광역시|시)?|인천(?:광역시|시)?|광주(?:광역시|시)?|대전(?:광역시|시)?|울산(?:광역시|시)?|세종(?:특별자치시|시)?|경기(?:도)?|강원(?:특별자치도|도)?|충북|충청북도|충남|충청남도|전북|전북특별자치도|전라북도|전남|전라남도|경북|경상북도|경남|경상남도|제주(?:특별자치도|도)?)',
  );

  static final RegExp _adminPrefixRepeatRe = RegExp(
    r'(서울|부산|대구|인천|광주|대전|울산|세종|경기|강원|충북|충남|전북|전남|경북|경남|제주)\s+[가-힣]+(?:시|군|구)(?:\s+[가-힣]+구)?',
  );

  static final RegExp _dongTokenRe = RegExp(r'^[가-힣]{1,6}(?:동|읍|면|리|가)$');

  /// 주소가 광역 시/도 접두어를 포함하고 있는지 확인
  static bool hasSidoPrefix(String address) {
    final s = _spaceKoreanAdminTokens(normalizeAddressForGeocode(address));
    return s.isNotEmpty && _sidoPrefixRe.hasMatch(s);
  }

  /// 두 좌표 간 직선거리(km, Haversine)
  static double distanceKm(
    double lat1,
    double lng1,
    double lat2,
    double lng2,
  ) {
    const double earthRadiusKm = 6371.0;
    final dLat = _degToRad(lat2 - lat1);
    final dLng = _degToRad(lng2 - lng1);
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(_degToRad(lat1)) *
            math.cos(_degToRad(lat2)) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    return earthRadiusKm * c;
  }

  static double _degToRad(double deg) => deg * (math.pi / 180.0);

  /// 대한민국 영토 바운더리 체크 (위도 33.1~38.6, 경도 124.6~132.0).
  /// `null`, `0.0`, `NaN`, 해외 좌표를 모두 무효 처리합니다.
  static bool isValidSouthKoreaCoord(double? lat, double? lng) {
    if (lat == null || lng == null || lat.isNaN || lng.isNaN) return false;
    if (lat == 0.0 && lng == 0.0) return false;
    return lat >= 33.1 && lat <= 38.6 && lng >= 124.6 && lng <= 132.0;
  }

  static bool _isValidSouthKorea(Location loc) =>
      isValidSouthKoreaCoord(loc.latitude, loc.longitude);

  /// 대한민국 실제 행정구(자치구·일반구) 목록 — '압구정동' → '압구 정동' 같은 오절단 방지용
  static final RegExp _gluedGuDongRe = RegExp(
    r'(?:^|(?<=\s))('
    r'강남구|강동구|강북구|강서구|관악구|광진구|구로구|금천구|노원구|도봉구|동대문구|동작구|마포구|서대문구|서초구|성동구|성북구|송파구|양천구|영등포구|용산구|은평구|종로구|중구|중랑구|'
    r'금정구|남구|동구|동래구|부산진구|북구|사상구|사하구|서구|수영구|연제구|영도구|해운대구|'
    r'달서구|수성구|계양구|남동구|미추홀구|부평구|연수구|광산구|대덕구|유성구|'
    r'권선구|영통구|장안구|팔달구|분당구|수정구|중원구|덕양구|일산동구|일산서구|기흥구|수지구|처인구|단원구|상록구|만안구|동안구|소사구|오정구|원미구|'
    r'상당구|서원구|청원구|흥덕구|동남구|서북구|덕진구|완산구|마산합포구|마산회원구|성산구|의창구|진해구'
    r')([가-힣]{1,6}(?:동|읍|면|가|로|길))',
  );

  /// 붙여쓰기된 한국 행정구역을 지오코더가 잘 읽도록 띄어쓰기 보정합니다.
  /// 예) `부천시원미구 중동` → `부천시 원미구 중동`, `강남구역삼동` → `강남구 역삼동`, `본오동963-9` → `본오동 963-9`
  /// 주의: `압구정동`, `압구정로`처럼 이름 내부에 '구'가 포함된 동·도로명은 절대 분리하지 않습니다.
  static String _spaceKoreanAdminTokens(String input) {
    var s = input.trim();
    if (s.isEmpty) return '';
    // 시+구 붙여쓰기 분리 (예: 수원시팔달구 → 수원시 팔달구, 고양시일산동구 → 고양시 일산동구)
    s = s.replaceAllMapped(
      RegExp(r'([가-힣]{2,}시)([가-힣]{1,4}구)(?=\s|$|[가-힣\d])'),
      (m) => '${m.group(1)} ${m.group(2)}',
    );
    // 실제 행정구+동/읍/면/로/길 붙여쓰기만 안전 분리 (압구정동 오절단 방지)
    s = s.replaceAllMapped(
      _gluedGuDongRe,
      (m) => '${m.group(1)} ${m.group(2)}',
    );
    // 동/읍/면/리/가/로/길 뒤에 숫자 번지가 바로 붙은 경우 분리 (예: 본오동963-9 → 본오동 963-9)
    s = s.replaceAllMapped(
      RegExp(r'([가-힣]{1,8}(?:동|읍|면|리|가|로|길))(\d+(?:-\d+)?)'),
      (m) => '${m.group(1)} ${m.group(2)}',
    );
    return s.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// 티맵 등에서 같은 시/도+시/군/구가 두 번 반복된 이중 주소에서 뒤쪽 상세 주소를 우선 추출합니다.
  /// 예) `경기 안산시 상록구 본오동 경기 안산시 상록구 본오동 963-9` → `경기 안산시 상록구 본오동 963-9`
  static String? _extractDedupedDetailedAddress(String spaced) {
    final matches = _adminPrefixRepeatRe.allMatches(spaced).toList();
    if (matches.length < 2) return null;
    final p0 = matches[0].group(0)!.replaceAll(RegExp(r'\s+'), ' ');
    final p1 = matches[1].group(0)!.replaceAll(RegExp(r'\s+'), ' ');
    if (p0 == p1) {
      final tail = spaced.substring(matches[1].start).trim();
      if (tail.isNotEmpty && tail != spaced) return tail;
    }
    return null;
  }

  /// 지오코딩 시도 후보 문자열 목록을 우선순위(정밀 → 광역) 순으로 생성합니다.
  static List<String> buildGeocodeCandidates(String address) {
    final addr = address.trim();
    if (addr.isEmpty) return const [];

    final normalized = normalizeAddressForGeocode(addr);
    final base = normalized.isNotEmpty ? normalized : addr;
    final spaced = _spaceKoreanAdminTokens(base);

    final candidates = <String>[];
    void addCandidate(String s) {
      final t = s.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (t.isNotEmpty && !candidates.contains(t)) {
        candidates.add(t);
      }
    }

    // 1. 중복 행정구역(티맵 지번+도로명 병기)이 있으면 뒤쪽 상세 주소를 1순위로 시도
    final deduped = _extractDedupedDetailedAddress(spaced);
    if (deduped != null) {
      addCandidate(deduped);
    }

    final primary = deduped ?? spaced;
    addCandidate(primary);
    addCandidate(base);
    addCandidate(addr);

    // 2. 도로명/지번 행정 단위 + 번지/도로번호 보존 폴백
    final unitInfo = _extractUnitInfo(primary);
    if (unitInfo != null) {
      final unitOnly = unitInfo.unitOnly;
      if (unitInfo.roadSubBranch != null && unitInfo.numberAfterUnit != null) {
        addCandidate(
          '$unitOnly ${unitInfo.roadSubBranch} ${unitInfo.numberAfterUnit}',
        );
      }
      if (unitInfo.roadSubBranch != null) {
        addCandidate('$unitOnly ${unitInfo.roadSubBranch}');
      }
      if (unitInfo.numberAfterUnit != null) {
        addCandidate('$unitOnly ${unitInfo.numberAfterUnit}');
      }
      addCandidate(unitOnly);
    }

    // 3. 핵심 후보에 국가명('대한민국 ') 접두어 보강 (후보 과다로 인한 저장 지연 방지를 위해 상위 3개 핵심 후보에만 적용)
    final baseSnapshot = candidates.take(3).toList();
    for (final c in baseSnapshot) {
      if (!c.startsWith('대한민국')) {
        addCandidate('대한민국 $c');
      }
    }

    return candidates.take(6).toList();
  }

  static _AdminUnitInfo? _extractUnitInfo(String primary) {
    final tokens = primary.split(RegExp(r'\s+'));
    final List<String> unitTokens = [];
    String? roadSubBranch;
    String? numberAfterUnit;
    bool foundUnit = false;

    for (int i = 0; i < tokens.length; i++) {
      final t = tokens[i];
      // 예: "합정동삼아빌딩"처럼 동 뒤에 상호명이 붙여쓰기된 경우 동까지만 절삭
      final gluedDongMatch = RegExp(
        r'^([가-힣]{2,6}동)([가-힣]{2,})$',
      ).firstMatch(t);
      if (gluedDongMatch != null &&
          !t.endsWith('동') &&
          !t.endsWith('구') &&
          !t.endsWith('시') &&
          !t.endsWith('로') &&
          !t.endsWith('길')) {
        unitTokens.add(gluedDongMatch.group(1)!);
        foundUnit = true;
        break;
      }

      unitTokens.add(t);
      final isRoad = t.endsWith('로') || t.endsWith('길');
      final isDong = t.endsWith('동') ||
          t.endsWith('읍') ||
          t.endsWith('면') ||
          t.endsWith('리') ||
          t.endsWith('가');
      if (isRoad || isDong) {
        foundUnit = true;
        int nextIdx = i + 1;
        if (isRoad && nextIdx < tokens.length) {
          final maybeBranch = tokens[nextIdx];
          if (RegExp(r'^\d+(?:번길|길)$').hasMatch(maybeBranch)) {
            roadSubBranch = maybeBranch;
            nextIdx++;
          }
        }
        if (nextIdx < tokens.length) {
          final nextToken = tokens[nextIdx];
          if (RegExp(r'^\d+(?:-\d+)?(?:번지|호)?$').hasMatch(nextToken)) {
            numberAfterUnit = nextToken.replaceAll(RegExp(r'(?:번지|호)$'), '');
          }
        }
        break;
      }
    }

    if (!foundUnit) return null;
    return _AdminUnitInfo(
      unitOnly: unitTokens.join(' '),
      roadSubBranch: roadSubBranch,
      numberAfterUnit: numberAfterUnit,
    );
  }

  static Future<void> _ensureKoreanLocale() async {
    if (locationFromAddressOverride != null) return;
    if (_localeInitialized) return;
    _localeInitialized = true;
    try {
      await setLocaleIdentifier('ko_KR').timeout(const Duration(seconds: 2));
    } catch (_) {}
  }

  static Future<Location?> _geocodeRaw(
    String query, {
    Duration timeout = const Duration(seconds: 4),
  }) async {
    try {
      final locations = locationFromAddressOverride != null
          ? await locationFromAddressOverride!(query)
          : await locationFromAddress(query).timeout(timeout);
      for (final loc in locations) {
        if (_isValidSouthKorea(loc)) {
          return loc;
        }
      }
    } catch (e) {
      debugPrint('좌표 변환 실패 (주소: $query): $e');
    }
    return null;
  }

  static Future<Location?> _geocodeDongAnchor(String fullAdminName) async {
    final key = fullAdminName.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (key.isEmpty) return null;
    final cached = _dongAnchorCache[key];
    if (cached != null) return cached;

    final query = key.startsWith('대한민국') ? key : '대한민국 $key';
    var loc = await _geocodeRaw(query, timeout: const Duration(seconds: 4));
    // 1차 실패 시 단기 쓰로틀링·접두어 미매칭 방어를 위해 1회 재시도
    if (loc == null && key != query) {
      if (locationFromAddressOverride == null) {
        await Future<void>.delayed(const Duration(milliseconds: 120));
      }
      loc = await _geocodeRaw(key, timeout: const Duration(seconds: 4));
    }
    if (loc != null) {
      if (_dongAnchorCache.length >= _maxAnchorCacheSize) {
        _dongAnchorCache.remove(_dongAnchorCache.keys.first);
      }
      _dongAnchorCache[key] = loc;
    }
    return loc;
  }

  static Future<List<String>> _searchLocalAddressDb(String query) async {
    if (addressSearchOverride != null) {
      return addressSearchOverride!(query);
    }
    try {
      return await AddressRepository().search(query);
    } catch (_) {
      return const [];
    }
  }

  /// 시/도 문자열에서 권역 키 추출 (예: '서울 성북구 길음동' → '서울', '경기 부천시' → '경기')
  static String? _extractSidoRegionKey(String? address) {
    if (address == null || address.trim().isEmpty) return null;
    final s = _spaceKoreanAdminTokens(normalizeAddressForGeocode(address));
    final m = _sidoPrefixRe.firstMatch(s);
    if (m == null) return null;
    final raw = m.group(0)!.replaceFirst(RegExp(r'^대한민국\s+'), '').trim();
    if (raw.startsWith('서울')) return '서울';
    if (raw.startsWith('경기')) return '경기';
    if (raw.startsWith('인천')) return '인천';
    if (raw.startsWith('부산')) return '부산';
    if (raw.startsWith('대구')) return '대구';
    if (raw.startsWith('광주')) return '광주';
    if (raw.startsWith('대전')) return '대전';
    if (raw.startsWith('울산')) return '울산';
    if (raw.startsWith('세종')) return '세종';
    if (raw.startsWith('강원')) return '강원';
    if (raw.startsWith('충북') || raw.startsWith('충청북')) return '충북';
    if (raw.startsWith('충남') || raw.startsWith('충청남')) return '충남';
    if (raw.startsWith('전북') || raw.startsWith('전라북')) return '전북';
    if (raw.startsWith('전남') || raw.startsWith('전라남')) return '전남';
    if (raw.startsWith('경북') || raw.startsWith('경상북')) return '경북';
    if (raw.startsWith('경남') || raw.startsWith('경상남')) return '경남';
    if (raw.startsWith('제주')) return '제주';
    return null;
  }

  static bool _isMetroRegion(String? regionKey) =>
      regionKey == '서울' || regionKey == '경기' || regionKey == '인천';

  static bool _isMajorCityRegion(String? regionKey) =>
      regionKey == '서울' ||
      regionKey == '부산' ||
      regionKey == '대구' ||
      regionKey == '인천' ||
      regionKey == '광주' ||
      regionKey == '대전' ||
      regionKey == '울산';

  /// 특별시·광역시 도심 동/가 단위는 2.5km, 읍·면·리 및 일반 시·군은 5.0km 허용 반경 적용
  static double _detailAnchorLimitKm(String fullAdminOrUnit) {
    final trimmed = fullAdminOrUnit.trim();
    final tokens = trimmed.split(RegExp(r'\s+')).where((e) => e.isNotEmpty).toList();
    if (tokens.isEmpty) return maxDetailAnchorDistanceKm;
    final last = tokens.last;
    final region = _extractSidoRegionKey(trimmed);
    if (_isMajorCityRegion(region) &&
        (last.endsWith('동') || last.endsWith('가'))) {
      return maxMetroDongDetailAnchorDistanceKm;
    }
    return maxDetailAnchorDistanceKm;
  }

  /// 후보 풀 행정구역(`서울특별시 강남구 논현동`)의 자치구/일반구 명칭이
  /// 상세 상호·주소 문자열(`강남서초출장타이어 배터리교체전문점`)에 명시적으로 포함되어 있는지 검사합니다.
  /// 1글자 구(`중구`, `동구`, `서구`, `남구`, `북구`)는 오탐 방지를 위해 `'구'`까지 포함된 경우만 인정합니다.
  static bool _detailMatchesCandidateGu(String fullAdmin, String detail) {
    final compactDetail = detail.replaceAll(RegExp(r'\s+'), '');
    if (compactDetail.isEmpty) return false;
    final tokens = fullAdmin.trim().split(RegExp(r'\s+'));
    for (final t in tokens) {
      if (!t.endsWith('구')) continue;
      if (compactDetail.contains(t)) return true;
      final stem = t.substring(0, t.length - 1);
      // 2글자 이상 구 어근만 인정 (예: '강남', '서초', '남동', '은평', '분당', '수지')
      if (stem.length >= 2 && compactDetail.contains(stem)) {
        return true;
      }
    }
    return false;
  }

  /// 대리운전 요금(`grossFare`)과 출발↔도착 직선거리(`peerDistKm`)의 물리적 정합성을 비대칭 평가합니다.
  /// - [하한선 위반(저가 + 장거리)]: 경유지 유무와 무관하게 물리적으로 불가능하므로 강력 감점 (`-15 ~ -70점`)
  /// - [고가 + 단거리]: 심야할증·대기료·경유지·VIP콜 예외가 있으므로 절대 감점하지 않음 (`0점`)
  /// - [요금-거리 구간 일치]: 경유지가 없을 때만 소폭 보조 가점 (`+8 ~ +15점`)
  static double evaluateFareDistanceScore({
    required int? grossFare,
    required double peerDistKm,
    bool hasWaypoint = false,
  }) {
    if (grossFare == null || grossFare <= 0) return 0.0;

    // 1. 보수적 물리 하한선 체크 (직선 12km 이상 장거리 후보에 대해서만 적용)
    // 실주행은 보통 직선거리 × 1.25~1.4배이므로, 10,000 + (d - 5) * 650 미만은 초저가 콜 기준에도 물리적 불가
    if (peerDistKm >= 12.0) {
      final minPlausibleFare = 10000.0 + (peerDistKm - 5.0) * 650.0;
      if (grossFare < minPlausibleFare) {
        final shortfallRatio = (minPlausibleFare - grossFare) / minPlausibleFare;
        if (shortfallRatio >= 0.25) return -70.0;
        if (shortfallRatio >= 0.10) return -35.0;
        return -15.0;
      }
    }

    // 2. 경유지가 없을 때 요금대-거리 구간 적합도 보조 가점 (고가 단거리 감점 없음)
    if (!hasWaypoint) {
      if (grossFare <= 22000 && peerDistKm <= 10.0) {
        return 8.0;
      }
      if (grossFare >= 35000 && peerDistKm >= 15.0 && peerDistKm <= 65.0) {
        final expectedStraightKm = (grossFare - 10000.0) / 1100.0;
        if ((peerDistKm - expectedStraightKm).abs() <= 15.0) {
          return 15.0;
        }
      }
    }

    return 0.0;
  }

  /// 시/도 누락 주소에서 동 토큰과 나머지 상세 주소(건물/아파트/번지)를 분리합니다.
  /// 예) `압구정동 한양1차아파트` → dongToken=`압구정동`, detail=`한양1차아파트`
  static ({String dongToken, String? guToken, String detail})?
      _extractShortDongParts(String normalized) {
    final tokens = normalized.split(RegExp(r'\s+')).where((e) => e.isNotEmpty).toList();
    if (tokens.isEmpty) return null;

    String? guToken;
    for (int i = 0; i < tokens.length; i++) {
      final t = tokens[i];
      if (i == 0 && RegExp(r'^[가-힣]{1,5}(?:시|군|구)$').hasMatch(t)) {
        guToken = t;
        continue;
      }
      // 동+건물명 붙여쓰기 분리 (예: 합정동삼아빌딩)
      final glued = RegExp(r'^([가-힣]{2,6}동)([가-힣]{2,})$').firstMatch(t);
      if (glued != null &&
          !t.endsWith('동') &&
          !t.endsWith('구') &&
          !t.endsWith('시') &&
          !t.endsWith('로') &&
          !t.endsWith('길')) {
        final rest = [glued.group(2)!, ...tokens.sublist(i + 1)].join(' ').trim();
        return (dongToken: glued.group(1)!, guToken: guToken, detail: rest);
      }
      if (_dongTokenRe.hasMatch(t)) {
        final rest = tokens.sublist(i + 1).join(' ').trim();
        return (dongToken: t, guToken: guToken, detail: rest);
      }
      // 첫 2토큰 안에 동 단위가 없으면 중단
      if (i >= 2) break;
    }
    return null;
  }

  /// 시/도 없는 주소(예: `압구정동 한양1차아파트`, `신사동 가로수길`, `논현동 강남서초출장타이어`)를
  /// 1순위: 유일 행정동 → 2순위: 콜카드 내부 불변 팩트(상호 구 힌트 + 요금 물리 검증 + 도착지 거리·동일 시/도 + 상세 건물명)
  /// → 3순위: 조건부 GPS → 4순위: 행정동 앵커 반경 검증(도심 2.5km / 외곽 5km)
  /// 순으로 안전하게 좌표 변환합니다.
  static Future<Location?> _resolveWithoutSidoPrefix(
    String normalized, {
    double? peerLat,
    double? peerLng,
    String? peerAddress,
    double? hintGpsLat,
    double? hintGpsLng,
    int? grossFare,
    bool hasWaypoint = false,
  }) async {
    final parts = _extractShortDongParts(normalized);
    if (parts == null) return null;

    final rawMatches = await _searchLocalAddressDb(parts.dongToken);
    if (rawMatches.isEmpty) return null;

    // 마지막 행정구역 토큰이 dongToken과 정확히 일치하는 행만 필터 (예: 길음동 ↔ 길음리 오매칭 방지)
    var exactMatches = rawMatches.where((fullName) {
      final toks = fullName.trim().split(RegExp(r'\s+'));
      return toks.isNotEmpty && toks.last == parts.dongToken;
    }).toList();

    // 입력에 시/군/구 토큰(예: '강남구 신사동', '부천시 중동')이 포함되어 있으면 그 구로 좁힘
    if (parts.guToken != null && exactMatches.length > 1) {
      final guFiltered = exactMatches
          .where((m) => m.contains(parts.guToken!))
          .toList();
      if (guFiltered.isNotEmpty) {
        exactMatches = guFiltered;
      }
    }

    if (exactMatches.isEmpty) return null;

    // [1순위] 전국 유일 행정동 (예: 압구정동 → 서울특별시 강남구 압구정동)
    if (exactMatches.length == 1) {
      return _geocodeFullAdminWithAnchorGuard(
        exactMatches.first,
        detail: parts.detail,
      );
    }

    // [2~3순위] 동명이인 행정동 (예: 논현동 2곳, 신사동 2곳, 삼성동 2곳, 중동 13곳)
    final peerRegion = _extractSidoRegionKey(peerAddress);

    // [1.5순위 단축 확정] 상세 상호명에 후보 자치구 어근(예: '강남서초출장타이어' → '강남구')이
    // 유일하게 매칭되고 도착지 시/도(peerRegion)와도 일치하면 불필요한 타 지역 지오코딩 호출 없이 즉시 확정
    if (parts.detail.isNotEmpty) {
      final detailGuMatches = exactMatches
          .where((full) => _detailMatchesCandidateGu(full, parts.detail))
          .toList();
      if (detailGuMatches.length == 1 &&
          peerRegion != null &&
          _extractSidoRegionKey(detailGuMatches.first) == peerRegion) {
        final fastResolved = await _geocodeFullAdminWithAnchorGuard(
          detailGuMatches.first,
          detail: parts.detail,
        );
        if (fastResolved != null) {
          debugPrint(
            '동명이인 행정동 구 힌트 단축 확정 ($normalized → ${detailGuMatches.first})',
          );
          return fastResolved;
        }
      }
    }

    // 후보가 많으면 상세 구 힌트 + 상대방(도착지) 시/도·수도권 권역 우선으로 상위 최대 5개 선별
    final prioritized = List<String>.from(exactMatches);
    prioritized.sort((a, b) {
      int rank(String full) {
        final hasGuHint =
            parts.detail.isNotEmpty && _detailMatchesCandidateGu(full, parts.detail);
        final r = _extractSidoRegionKey(full);
        int base = 2;
        if (peerRegion != null) {
          if (r == peerRegion) {
            base = 0;
          } else if (_isMetroRegion(peerRegion) && _isMetroRegion(r)) {
            base = 1;
          }
        }
        return base * 2 + (hasGuHint ? 0 : 1);
      }

      return rank(a).compareTo(rank(b));
    });

    final candidatesToEval = prioritized.take(5).toList();
    final hasPeerCoord = isValidSouthKoreaCoord(peerLat, peerLng);
    final hasGpsCoord = isValidSouthKoreaCoord(hintGpsLat, hintGpsLng);

    final evaluated = <_EvaluatedDongCandidate>[];
    for (final fullAdmin in candidatesToEval) {
      final anchor = await _geocodeDongAnchor(fullAdmin);
      if (anchor == null) continue;

      final anchorLimitKm = _detailAnchorLimitKm(fullAdmin);
      Location chosen = anchor;
      bool detailMatchedWithinAnchor = false;
      if (parts.detail.isNotEmpty) {
        final detailLoc = await _geocodeRaw('대한민국 $fullAdmin ${parts.detail}');
        if (detailLoc != null) {
          final distFromAnchor = distanceKm(
            detailLoc.latitude,
            detailLoc.longitude,
            anchor.latitude,
            anchor.longitude,
          );
          if (distFromAnchor <= anchorLimitKm) {
            chosen = detailLoc;
            // 단순 동 중심 좌표가 아닌 실제 상세 위치가 잡힌 경우 보너스 부여
            detailMatchedWithinAnchor = distFromAnchor > 0.03;
          }
        }
      }

      final double? peerDist = hasPeerCoord
          ? distanceKm(chosen.latitude, chosen.longitude, peerLat!, peerLng!)
          : null;
      final double? gpsDist = hasGpsCoord
          ? distanceKm(anchor.latitude, anchor.longitude, hintGpsLat!, hintGpsLng!)
          : null;
      final bool guHintMatched =
          parts.detail.isNotEmpty && _detailMatchesCandidateGu(fullAdmin, parts.detail);

      evaluated.add(
        _EvaluatedDongCandidate(
          fullAdmin: fullAdmin,
          location: chosen,
          detailMatched: detailMatchedWithinAnchor,
          guHintMatched: guHintMatched,
          peerDistKm: peerDist,
          gpsDistKm: gpsDist,
        ),
      );
    }

    if (evaluated.isEmpty) return null;
    if (evaluated.length == 1) {
      final only = evaluated.first;
      // 1순위 동일 시/도 후보가 앵커 일시 실패로 탈락하고 타 시/도 후보만 단독 생존했는데
      // 요금 물리 하한선까지 명백히 위반(-35 이하)하면 엉뚱한 타 지역 좌표를 심지 않고 중단
      if (candidatesToEval.length > 1 &&
          peerRegion != null &&
          _extractSidoRegionKey(only.fullAdmin) != peerRegion &&
          only.peerDistKm != null) {
        final farePenalty = evaluateFareDistanceScore(
          grossFare: grossFare,
          peerDistKm: only.peerDistKm!,
          hasWaypoint: hasWaypoint,
        );
        if (farePenalty <= -35.0) {
          debugPrint(
            '동명이인 단독 타지역 후보 차단 ($normalized → ${only.fullAdmin}, fareScore=${farePenalty.toStringAsFixed(1)})',
          );
          return null;
        }
      }
      return only.location;
    }

    final double? minPeerDist = hasPeerCoord
        ? evaluated
            .map((e) => e.peerDistKm!)
            .reduce((a, b) => a < b ? a : b)
        : null;

    // 불변 팩트(구 힌트 + 요금 물리 검증 + 도착지 거리·동일 시/도 + 건물명 매칭) 최우선 점수 산정 + 조건부 GPS 타이브레이커
    _EvaluatedDongCandidate best = evaluated.first;
    double bestScore = -1e9;
    for (final c in evaluated) {
      double score = 0.0;

      // 2순위 A: 상세 상호·주소 내 후보 자치구 어근 일치 (예: '강남서초출장타이어' ↔ 강남구)
      if (c.guHintMatched) {
        score += 25.0;
      }

      // 2순위 B: 상세 건물/아파트명이 해당 행정동 허용 반경 내에서 실제 매칭됨
      // (비정형 업종 키워드 퍼지 오탐이 도착지 거리·시/도·요금 팩트를 역전하지 않도록 +18로 제한)
      if (c.detailMatched) {
        score += 18.0;
      }

      // 2순위 C: 같은 콜의 상대방(도착지)과의 거리 + 시/도 권역 비교 (동시 반영)
      if (c.peerDistKm != null) {
        final d = c.peerDistKm!;
        if (d > 80.0) {
          // 타 시/도 원거리(예: 서울↔대전 145km, 서울↔부산 330km) 강력 감점
          score -= 120.0;
        } else {
          // 가까울수록 높은 점수 (최대 50점)
          score += math.max(0.0, 50.0 - d * 1.2);
        }

        // 2순위 D: 대리운전 요금 기반 물리적 거리 정합성 (저가 장거리 강력 감점 + 요금대 구간 보조 가점)
        score += evaluateFareDistanceScore(
          grossFare: grossFare,
          peerDistKm: d,
          hasWaypoint: hasWaypoint,
        );
      }

      // 동일 시/도 권역 가점 (peerDistKm 유무와 무관하게 항상 반영)
      if (peerRegion != null) {
        final r = _extractSidoRegionKey(c.fullAdmin);
        if (r == peerRegion) {
          score += 25.0;
        } else if (_isMetroRegion(peerRegion) && _isMetroRegion(r)) {
          score += 5.0;
        }
      }

      // 3순위: 조건부 실시간 GPS 타이브레이커
      // - 후보 동 반경 3km 이내 AND 상대방(도착지)과 모순되지 않을 때만 소폭 가점(+12)
      // - 타 지역(집)에서 갤러리 재캡처 시에는 2순위(도착지/건물명/요금)를 절대 뒤집지 못함
      if (c.gpsDistKm != null && c.gpsDistKm! <= gpsTieBreakerRadiusKm) {
        final fareSupportsDistance = c.peerDistKm != null &&
            evaluateFareDistanceScore(
                  grossFare: grossFare,
                  peerDistKm: c.peerDistKm!,
                  hasWaypoint: hasWaypoint,
                ) >
                0;
        final bool contradictsPeer = !fareSupportsDistance &&
            c.peerDistKm != null &&
            minPeerDist != null &&
            (c.peerDistKm! - minPeerDist) > 15.0;
        if (!contradictsPeer) {
          score += 12.0;
        }
      }

      if (score > bestScore) {
        bestScore = score;
        best = c;
      }
    }

    debugPrint(
      '동명이인 행정동 판별 완료 ($normalized → ${best.fullAdmin}, score=${bestScore.toStringAsFixed(1)})',
    );
    return best.location;
  }

  /// 확정된 풀 행정동(`fullAdmin`)과 상세 지명(`detail`)을 지오코딩하되,
  /// 상세 좌표가 행정동 중심(anchor)에서 허용 반경(도심 동/가 2.5km, 외곽 5km)을 벗어나면
  /// 오매칭으로 폐기하고 anchor를 반환합니다.
  static Future<Location?> _geocodeFullAdminWithAnchorGuard(
    String fullAdmin, {
    required String detail,
  }) async {
    final anchor = await _geocodeDongAnchor(fullAdmin);
    final limitKm = _detailAnchorLimitKm(fullAdmin);

    if (detail.isNotEmpty) {
      final detailQueries = <String>[
        '대한민국 $fullAdmin $detail',
        '$fullAdmin $detail',
      ];
      for (final q in detailQueries) {
        final detailLoc = await _geocodeRaw(q);
        if (detailLoc != null) {
          if (anchor != null) {
            final dist = distanceKm(
              detailLoc.latitude,
              detailLoc.longitude,
              anchor.latitude,
              anchor.longitude,
            );
            if (dist > limitKm) {
              debugPrint(
                '지오코딩 오매칭 차단: "$q" 좌표가 "$fullAdmin" 중심에서 ${dist.toStringAsFixed(1)}km 이탈 (허용 ${limitKm.toStringAsFixed(1)}km) → 행정동 좌표로 폴백',
              );
              continue;
            }
          }
          return detailLoc;
        }
      }
    }

    return anchor;
  }

  /// 상세 주소로 좌표 변환을 시도하고,
  /// 1) 시/도 누락 시 로컬 `address.db` 기반 풀주소 보강 + 동명이인 판별(구 힌트·요금 물리 검증·도착지 거리/시도 + 조건부 GPS),
  /// 2) 상세 주소 좌표의 행정동 중심 이탈(도심 2.5km / 외곽 5km) 자동 차단,
  /// 3) 정제·띄어쓰기 보정·번지/도로명·동 단위·대한민국 접두어 폴백 순으로 좌표를 구합니다.
  /// 대한민국 영토 내의 좌표가 아니면 null을 반환합니다.
  static Future<Location?> getCoordinateFromAddressFallback(
    String address, {
    double? peerLat,
    double? peerLng,
    String? peerAddress,
    double? hintGpsLat,
    double? hintGpsLng,
    int? grossFare,
    bool hasWaypoint = false,
  }) async {
    final addr = address.trim();
    if (addr.isEmpty) return null;

    await _ensureKoreanLocale();

    final normalized = _spaceKoreanAdminTokens(normalizeAddressForGeocode(addr));
    final bool hasSido = normalized.isNotEmpty && _sidoPrefixRe.hasMatch(normalized);

    // [신규 1차] 시/도 누락 주소(예: '압구정동 한양1차아파트', '논현동 강남서초출장타이어')는
    // 로컬 address.db 로 풀행정구역을 먼저 보강하고 앵커 검증을 거침
    if (!hasSido && normalized.isNotEmpty) {
      final resolved = await _resolveWithoutSidoPrefix(
        normalized,
        peerLat: peerLat,
        peerLng: peerLng,
        peerAddress: peerAddress,
        hintGpsLat: hintGpsLat,
        hintGpsLng: hintGpsLng,
        grossFare: grossFare,
        hasWaypoint: hasWaypoint,
      );
      if (resolved != null) {
        return resolved;
      }
    }

    // [기존 2차 + 앵커 검증] 풀주소(시/도 포함) 또는 로컬 DB 미매칭 주소 처리
    final candidates = buildGeocodeCandidates(addr);
    final deduped = _extractDedupedDetailedAddress(normalized);
    final primary = deduped ?? normalized;
    final unitInfo = _extractUnitInfo(primary);
    final String? unitAnchorName = (hasSido && unitInfo != null)
        ? unitInfo.unitOnly
        : null;
    final double unitLimitKm = unitAnchorName != null
        ? _detailAnchorLimitKm(unitAnchorName)
        : maxDetailAnchorDistanceKm;

    Location? unitAnchorLoc;
    bool anchorLoaded = false;
    Future<Location?> getUnitAnchor() async {
      if (anchorLoaded) return unitAnchorLoc;
      anchorLoaded = true;
      if (unitAnchorName == null) return null;
      unitAnchorLoc = await _geocodeDongAnchor(unitAnchorName);
      return unitAnchorLoc;
    }

    final bool hasPeerCoordForFallback =
        isValidSouthKoreaCoord(peerLat, peerLng);

    for (final candidate in candidates) {
      final loc = await _geocodeRaw(candidate);
      if (loc == null) continue;

      // 시/도 누락 주소의 2차 폴백이 요금 물리 하한선을 명백히 위반(-35 이하)하는 타 지역 좌표면 차단
      if (!hasSido && hasPeerCoordForFallback) {
        final fallbackPeerDist = distanceKm(
          loc.latitude,
          loc.longitude,
          peerLat!,
          peerLng!,
        );
        final fareCheck = evaluateFareDistanceScore(
          grossFare: grossFare,
          peerDistKm: fallbackPeerDist,
          hasWaypoint: hasWaypoint,
        );
        if (fareCheck <= -35.0) {
          debugPrint(
            '2차 폴백 요금 물리 위반 차단: "$candidate" (상대지 거리 ${fallbackPeerDist.toStringAsFixed(1)}km, fareScore=${fareCheck.toStringAsFixed(1)})',
          );
          continue;
        }
      }

      // 풀주소 상세 후보(건물/아파트명 포함)가 행정동 중심에서 허용 반경 초과 이탈하면 오매칭으로 건너뜀
      final bool isBroaderThanUnit = unitAnchorName != null &&
          candidate != unitAnchorName &&
          candidate != '대한민국 $unitAnchorName';
      if (isBroaderThanUnit) {
        final anchor = await getUnitAnchor();
        if (anchor != null) {
          final dist = distanceKm(
            loc.latitude,
            loc.longitude,
            anchor.latitude,
            anchor.longitude,
          );
          if (dist > unitLimitKm) {
            debugPrint(
              '풀주소 오매칭 차단: "$candidate" 좌표가 "$unitAnchorName" 중심에서 ${dist.toStringAsFixed(1)}km 이탈 (허용 ${unitLimitKm.toStringAsFixed(1)}km)',
            );
            continue;
          }
        }
      }

      if (candidate != addr) {
        debugPrint('폴백 좌표 변환 성공 (주소: $candidate)');
      }
      return loc;
    }

    if (unitAnchorLoc != null) {
      return unitAnchorLoc;
    }

    return null;
  }
}

class _AdminUnitInfo {
  final String unitOnly;
  final String? roadSubBranch;
  final String? numberAfterUnit;

  const _AdminUnitInfo({
    required this.unitOnly,
    this.roadSubBranch,
    this.numberAfterUnit,
  });
}

class _EvaluatedDongCandidate {
  final String fullAdmin;
  final Location location;
  final bool detailMatched;
  final bool guHintMatched;
  final double? peerDistKm;
  final double? gpsDistKm;

  const _EvaluatedDongCandidate({
    required this.fullAdmin,
    required this.location,
    required this.detailMatched,
    this.guHintMatched = false,
    this.peerDistKm,
    this.gpsDistKm,
  });
}
