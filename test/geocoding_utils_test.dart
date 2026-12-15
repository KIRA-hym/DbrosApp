import 'package:dbros_app/utils/geocoding_utils.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geocoding/geocoding.dart';

Location _loc(double lat, double lng) =>
    Location(latitude: lat, longitude: lng, timestamp: DateTime(2026, 12, 3));

void main() {
  tearDown(() {
    GeocodingUtils.resetForTest();
  });

  group('GeocodingUtils 지오코딩 오매칭 차단 및 동명이인 행정동 판별', () {
    test('제보 사례: 압구정동 한양1차아파트가 성북동(8.8km 이탈)으로 튀면 차단하고 강남구 압구정동으로 폴백', () async {
      final apgujeong = _loc(37.5273, 127.0427);
      final seongbuk = _loc(37.5966, 126.9941); // 약 8.8km 이탈 (오매칭)

      GeocodingUtils.addressSearchOverride = (query) async {
        if (query == '압구정동') return ['서울특별시 강남구 압구정동'];
        return const [];
      };
      GeocodingUtils.locationFromAddressOverride = (query) async {
        if (query == '대한민국 서울특별시 강남구 압구정동') return [apgujeong];
        if (query.contains('한양1차아파트')) return [seongbuk]; // 오매칭 시뮬레이션
        return const [];
      };

      final result = await GeocodingUtils.getCoordinateFromAddressFallback(
        '압구정동 한양1차아파트',
        peerLat: 37.6062,
        peerLng: 127.0241,
        peerAddress: '서울 성북구 길음동 길음뉴타운2단지 푸르지오아파트 219동',
      );

      expect(result, isNotNull);
      expect(result!.latitude, closeTo(apgujeong.latitude, 0.001));
      expect(result.longitude, closeTo(apgujeong.longitude, 0.001));
    });

    test('정상 상세 좌표(행정동 중심에서 5km 이내)는 정밀 아파트 좌표를 그대로 채택', () async {
      final apgujeongCenter = _loc(37.5270, 127.0390);
      final hanyangApt = _loc(37.5274, 127.0427); // 약 0.33km 거리

      GeocodingUtils.addressSearchOverride = (query) async {
        if (query == '압구정동') return ['서울특별시 강남구 압구정동'];
        return const [];
      };
      GeocodingUtils.locationFromAddressOverride = (query) async {
        if (query == '대한민국 서울특별시 강남구 압구정동') return [apgujeongCenter];
        if (query.contains('한양1차아파트')) return [hanyangApt];
        return const [];
      };

      final result = await GeocodingUtils.getCoordinateFromAddressFallback(
        '압구정동 한양1차아파트',
      );

      expect(result, isNotNull);
      expect(result!.latitude, closeTo(hanyangApt.latitude, 0.0001));
      expect(result.longitude, closeTo(hanyangApt.longitude, 0.0001));
    });

    test('타 시/도 동명이인(삼성동: 서울 강남 vs 대전 동구) — 도착지(서울 길음동) 기준으로 서울 강남구 선택', () async {
      final gangnamSamsung = _loc(37.5140, 127.0565);
      final daejeonSamsung = _loc(36.3420, 127.4340);

      GeocodingUtils.addressSearchOverride = (query) async {
        if (query == '삼성동') {
          return ['대전광역시 동구 삼성동', '서울특별시 강남구 삼성동'];
        }
        return const [];
      };
      GeocodingUtils.locationFromAddressOverride = (query) async {
        if (query.contains('서울특별시 강남구 삼성동')) return [gangnamSamsung];
        if (query.contains('대전광역시 동구 삼성동')) return [daejeonSamsung];
        return const [];
      };

      final result = await GeocodingUtils.getCoordinateFromAddressFallback(
        '삼성동 코엑스앞',
        peerLat: 37.6062,
        peerLng: 127.0241,
        peerAddress: '서울 성북구 길음동',
      );

      expect(result, isNotNull);
      expect(result!.latitude, closeTo(gangnamSamsung.latitude, 0.001));
      expect(result.longitude, closeTo(gangnamSamsung.longitude, 0.001));
    });

    test('갤러리 재캡처 오판 방어: 은평구 집(GPS)에서 강남→서초 콜을 재캡처해도 불변 팩트로 강남구 신사동 선택', () async {
      final gangnamSinsa = _loc(37.5236, 127.0228);
      final gangnamGarosu = _loc(37.5205, 127.0230); // 강남 신사동 내 실제 건물 매칭
      final eunpyeongSinsa = _loc(37.5985, 126.9114);
      final banpoPeer = _loc(37.5045, 127.0049); // 도착지: 서울 서초구 반포동

      GeocodingUtils.addressSearchOverride = (query) async {
        if (query == '신사동') {
          return ['서울특별시 은평구 신사동', '서울특별시 강남구 신사동'];
        }
        return const [];
      };
      GeocodingUtils.locationFromAddressOverride = (query) async {
        if (query == '대한민국 서울특별시 강남구 신사동') return [gangnamSinsa];
        if (query == '대한민국 서울특별시 강남구 신사동 가로수길타워') return [gangnamGarosu];
        if (query == '대한민국 서울특별시 은평구 신사동') return [eunpyeongSinsa];
        return const []; // 은평구에는 가로수길타워 없음
      };

      final result = await GeocodingUtils.getCoordinateFromAddressFallback(
        '신사동 가로수길타워',
        peerLat: banpoPeer.latitude,
        peerLng: banpoPeer.longitude,
        peerAddress: '서울 서초구 반포동',
        // 기사님이 은평구 집에서 갤러리 재캡처한 상황 시뮬레이션
        hintGpsLat: 37.5980,
        hintGpsLng: 126.9120,
      );

      expect(result, isNotNull);
      expect(result!.latitude, closeTo(gangnamGarosu.latitude, 0.001));
      expect(result.longitude, closeTo(gangnamGarosu.longitude, 0.001));
    });

    test('실시간 자동등록 동점 시: 은평구 신사동 현장에서 명동행 콜이면 조건부 GPS 타이브레이커로 은평구 신사동 선택', () async {
      final gangnamSinsa = _loc(37.5236, 127.0228); // 명동까지 약 5.7km
      final eunpyeongSinsa = _loc(37.5985, 126.9114); // 명동까지 약 7.1km (비등)
      final myeongdongPeer = _loc(37.5636, 126.9826);

      GeocodingUtils.addressSearchOverride = (query) async {
        if (query == '신사동') {
          return ['서울특별시 강남구 신사동', '서울특별시 은평구 신사동'];
        }
        return const [];
      };
      GeocodingUtils.locationFromAddressOverride = (query) async {
        if (query == '대한민국 서울특별시 강남구 신사동') return [gangnamSinsa];
        if (query == '대한민국 서울특별시 은평구 신사동') return [eunpyeongSinsa];
        return const [];
      };

      final result = await GeocodingUtils.getCoordinateFromAddressFallback(
        '신사동 무명상가',
        peerLat: myeongdongPeer.latitude,
        peerLng: myeongdongPeer.longitude,
        peerAddress: '서울 중구 명동',
        // 은평구 신사동 현장에서 실시간 캡처 (0.3km 이내)
        hintGpsLat: 37.5990,
        hintGpsLng: 126.9125,
      );

      expect(result, isNotNull);
      expect(result!.latitude, closeTo(eunpyeongSinsa.latitude, 0.001));
      expect(result.longitude, closeTo(eunpyeongSinsa.longitude, 0.001));
    });

    test('풀주소(시/도 포함) 상세 검색이 5km 이상 엉뚱한 구로 튀면 행정동 중심 좌표로 안전 폴백', () async {
      final gileum = _loc(37.6062, 127.0241);
      final wrongGangnam = _loc(37.5000, 127.0360); // 11.8km 이탈

      GeocodingUtils.locationFromAddressOverride = (query) async {
        if (query == '대한민국 서울 성북구 길음동' || query == '서울 성북구 길음동') {
          return [gileum];
        }
        if (query.contains('미확인건물')) return [wrongGangnam];
        return const [];
      };

      final result = await GeocodingUtils.getCoordinateFromAddressFallback(
        '서울 성북구 길음동 미확인건물',
      );

      expect(result, isNotNull);
      expect(result!.latitude, closeTo(gileum.latitude, 0.001));
      expect(result.longitude, closeTo(gileum.longitude, 0.001));
    });

    test('띄어쓰기 보정: 압구정동·압구정로는 쪼개지지 않고 강남구역삼동·수원시팔달구인계동은 정상 분리', () {
      final apguCandidates = GeocodingUtils.buildGeocodeCandidates('압구정동 한양1차아파트');
      expect(apguCandidates.first, '압구정동 한양1차아파트');
      expect(apguCandidates, isNot(contains('압구 정동 한양1차아파트')));
      expect(apguCandidates, contains('압구정동'));

      final apguRoad = GeocodingUtils.buildGeocodeCandidates('서울 강남구 압구정로 321');
      expect(apguRoad.first, '서울 강남구 압구정로 321');

      final gluedGangnam = GeocodingUtils.buildGeocodeCandidates('강남구역삼동 123');
      expect(gluedGangnam.first, '강남구 역삼동 123');

      final gluedSuwon = GeocodingUtils.buildGeocodeCandidates('수원시팔달구인계동 456');
      expect(gluedSuwon.first, '수원시 팔달구 인계동 456');
    });

    test('제보 사례(2026-12-13): 논현동 강남서초출장타이어 → 구 힌트 단축 확정 + 도심 2.5km 초과 서초구 튐 차단', () async {
      final gangnamNonhyeon = _loc(37.5133, 127.0314);
      final seochoDrift = _loc(37.4840, 127.0150); // 약 3.56km 이탈 (도심 2.5km 초과)
      final incheonNonhyeon = _loc(37.4006, 126.7224);
      final sangwangsimni = _loc(37.5644, 127.0308);
      final queried = <String>[];

      GeocodingUtils.addressSearchOverride = (query) async {
        if (query == '논현동') {
          return ['서울특별시 강남구 논현동', '인천광역시 남동구 논현동'];
        }
        return const [];
      };
      GeocodingUtils.locationFromAddressOverride = (query) async {
        queried.add(query);
        if (query == '대한민국 서울특별시 강남구 논현동') return [gangnamNonhyeon];
        if (query == '대한민국 인천광역시 남동구 논현동') return [incheonNonhyeon];
        if (query.contains('강남서초출장타이어')) return [seochoDrift];
        return const [];
      };

      final result = await GeocodingUtils.getCoordinateFromAddressFallback(
        '논현동 강남서초출장타이어 배터리교체전문점',
        peerLat: sangwangsimni.latitude,
        peerLng: sangwangsimni.longitude,
        peerAddress: '서울 성동구 상왕십리동 센트라스아파트 103동',
        grossFare: 19200,
      );

      expect(result, isNotNull);
      expect(result!.latitude, closeTo(gangnamNonhyeon.latitude, 0.001));
      expect(result.longitude, closeTo(gangnamNonhyeon.longitude, 0.001));
      // 구 힌트('강남') + 도착지 시/도('서울') 일치로 인천 논현동 불필요 호출 생략
      expect(queried.any((q) => q.contains('인천')), isFalse);
    });

    test('구 힌트 없는 동명이인(논현동)에서 인천 쪽 퍼지 POI 오탐(+18)이 떠도 요금 물리 검증+동일 시도로 서울 논현동 선택', () async {
      final gangnamNonhyeon = _loc(37.5133, 127.0314);
      final incheonNonhyeon = _loc(37.4006, 126.7224);
      final incheonFuzzyPoi = _loc(37.4050, 126.7290); // 인천 논현동 중심에서 0.76km (detailMatched=true 유도)
      final sangwangsimni = _loc(37.5644, 127.0308);

      GeocodingUtils.addressSearchOverride = (query) async {
        if (query == '논현동') {
          return ['서울특별시 강남구 논현동', '인천광역시 남동구 논현동'];
        }
        return const [];
      };
      GeocodingUtils.locationFromAddressOverride = (query) async {
        if (query == '대한민국 서울특별시 강남구 논현동') return [gangnamNonhyeon];
        if (query == '대한민국 인천광역시 남동구 논현동') return [incheonNonhyeon];
        // 최악 조건: 서울은 상세 미매칭, 인천만 부분 키워드로 퍼지 매칭 성공
        if (query == '대한민국 인천광역시 남동구 논현동 배터리교체전문점') {
          return [incheonFuzzyPoi];
        }
        return const [];
      };

      final result = await GeocodingUtils.getCoordinateFromAddressFallback(
        '논현동 배터리교체전문점',
        peerLat: sangwangsimni.latitude,
        peerLng: sangwangsimni.longitude,
        peerAddress: '서울 성동구 상왕십리동 센트라스아파트 103동',
        grossFare: 19200,
      );

      expect(result, isNotNull);
      expect(result!.latitude, closeTo(gangnamNonhyeon.latitude, 0.001));
      expect(result.longitude, closeTo(gangnamNonhyeon.longitude, 0.001));
    });

    test('1순위 서울 앵커가 일시 실패해도 요금 물리 하한선 위반 타 시/도 후보(인천 논현동)는 오매칭 차단', () async {
      final incheonNonhyeon = _loc(37.4006, 126.7224);
      final sangwangsimni = _loc(37.5644, 127.0308);

      GeocodingUtils.addressSearchOverride = (query) async {
        if (query == '논현동') {
          return ['서울특별시 강남구 논현동', '인천광역시 남동구 논현동'];
        }
        return const [];
      };
      GeocodingUtils.locationFromAddressOverride = (query) async {
        // 서울 논현동 앵커 실패 시뮬레이션, 인천 논현동 및 bare '논현동'은 인천으로 반환
        if (query.contains('서울특별시 강남구 논현동')) return const [];
        if (query.contains('논현동')) return [incheonNonhyeon];
        return const [];
      };

      final result = await GeocodingUtils.getCoordinateFromAddressFallback(
        '논현동 무명매장',
        peerLat: sangwangsimni.latitude,
        peerLng: sangwangsimni.longitude,
        peerAddress: '서울 성동구 상왕십리동 센트라스아파트 103동',
        grossFare: 19200,
      );

      expect(result, isNull);
    });

    test('요금 기반 물리 거리 정합성 비대칭 평가 검증', () {
      // 저가(19,200원) + 장거리(32.7km): 물리적 불가 강력 감점
      expect(
        GeocodingUtils.evaluateFareDistanceScore(
          grossFare: 19200,
          peerDistKm: 32.7,
        ),
        -70.0,
      );
      // 정상 단거리(19,200원 + 5.7km): 단거리 적합 가점
      expect(
        GeocodingUtils.evaluateFareDistanceScore(
          grossFare: 19200,
          peerDistKm: 5.7,
        ),
        8.0,
      );
      // 0원 후불콜: 요금 점수 비활성화
      expect(
        GeocodingUtils.evaluateFareDistanceScore(
          grossFare: 0,
          peerDistKm: 32.7,
        ),
        0.0,
      );
      // 고가(45,000원) + 단거리(5km): 대기료·할증·경유지 예외 존중(감점 없음)
      expect(
        GeocodingUtils.evaluateFareDistanceScore(
          grossFare: 45000,
          peerDistKm: 5.0,
        ),
        0.0,
      );
      // 고가(45,000원) + 장거리(32.7km): 경유지 없으면 적합 가점, 경유지 있으면 0
      expect(
        GeocodingUtils.evaluateFareDistanceScore(
          grossFare: 45000,
          peerDistKm: 32.7,
          hasWaypoint: false,
        ),
        15.0,
      );
      expect(
        GeocodingUtils.evaluateFareDistanceScore(
          grossFare: 45000,
          peerDistKm: 32.7,
          hasWaypoint: true,
        ),
        0.0,
      );
    });
  });
}
