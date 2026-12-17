import 'dart:ui';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

import 'package:dbros_app/utils/kakao_call_card_ocr.dart';
import 'package:dbros_app/utils/kakao_custom_call_ocr.dart';
import 'package:dbros_app/utils/logi_colmanner_ocr.dart';
import 'package:dbros_app/utils/logi_fare_parse.dart';
import 'package:dbros_app/utils/geocoding_utils.dart';
import 'package:dbros_app/utils/ocr_address_normalize.dart';
import 'package:dbros_app/utils/tmap_trip_detail_ocr.dart';

void main() {
  group('Kakao custom OCR regression', () {
    test('extracts labeled start/end and payment split', () {
      const rawText = '''
맞춤콜 프로 단독배정
출발 도보 759m(약11분)
도착 약 44분 운행
출발 상봉동 디즈니골프 상봉역점
도착 🤍 경기 성남시 분당구 분당로 17
약 44분 운행
실제 수익 카드 | 확정 | 36,000 P
추천가 콜밭도착 10점
거절 2 초 뒤 자동수락
''';

      final parsed = KakaoCustomCallOcr.parseScreen(const [], rawText);
      expect(parsed.startLocation, '상봉동 디즈니골프 상봉역점');
      expect(parsed.endLocation, '경기 성남시 분당구 분당로 17');
      expect(parsed.grossFare, 36000);
      expect(parsed.paymentMethod, '카드');
    });

    test('extracts destination with emoji and card fare', () {
      const rawText = '''
맞춤콜 프로 단독배정
출발 도보 2.6km(약44분)
도착 약 15분 운행
출발 정자동 푸른청과
도착 🤍 경기 용인 수지구 동천동 경기도 용인시 수지구 고기로 89
약 15분 운행
실제 수익 카드 | 확정 | 23,200 P
추천가 10점
거절 1 초 뒤 자동수락
''';

      final parsed = KakaoCustomCallOcr.parseScreen(const [], rawText);
      expect(parsed.startLocation, '정자동 푸른청과');
      expect(parsed.endLocation, '경기 용인 수지구 동천동 경기도 용인시 수지구 고기로 89');
      expect(parsed.grossFare, 23200);
      expect(parsed.paymentMethod, '카드');
    });

    test('multiline labeled departure and destination', () {
      const rawText = '''
맞춤콜 프로 단독배정
출발 도보 759m(약11분)
도착 약 44분 운행
출발 상봉동 디즈니골프
상봉역점 2층
도착 🤍 경기 성남시 분당구 분당로 17
분당타워 1201호
약 44분 운행
실제 수익 카드 | 확정 | 36,000 P
''';
      final parsed = KakaoCustomCallOcr.parseScreen(const [], rawText);
      expect(parsed.startLocation, '상봉동 디즈니골프 상봉역점 2층');
      expect(parsed.endLocation, '경기 성남시 분당구 분당로 17 분당타워 1201호');
      expect(parsed.grossFare, 36000);
    });

    test('handles map noise interleaved with addresses and alternative currency symbol', () {
      const rawText = '''
19:48 T•
J0성수
순환로
주장암간)
도착
맞춤콜
4고속도로-
북부간선후
출발
도착
출발 중랑구 면목동 365-11
거절
실제 카드| 확정 | 23,200®
수익 추천가골발도착 10점
프로 단독배정
서별내
도보 2.6km(약41분 )
세(으천고속도로-
경기 남양주시 별내5로 22
약 29분 운행
HD LTE* 90%
약 29분 운행
중랑
동별내
덕내로
0) 남별내
(C) 퇴계원
스도귀
구리
0)구리
스화고속도르
남구리
383
북부간선로
남양주
토평
1초뒤자동수락
60
kakao
86
''';
      final parsed = KakaoCustomCallOcr.parseScreen(const [], rawText);
      expect(parsed.startLocation, '중랑구 면목동 365-11');
      expect(parsed.endLocation, '경기 남양주시 별내5로 22');
      expect(parsed.grossFare, 23200);
      expect(parsed.paymentMethod, '카드');
    });
  });

  group('Kakao card OCR regression', () {
    test('general type1 with waypoint and card fare', () {
      const rawText = '''
배정 완료
배정취소 메뉴
중동
이치화로 용인동백점
죽전동 경유
경기 성남 분당구 수내동
파크타운대림아파트
100점
카드 | 확정
29,600 P
고객과 통화
고객과 메시지
고객과 만날 장소 길찾기
고객에게 위치정보가 공유됩니다.
밀어서 고객에게 도착알림
''';
      final parsed = KakaoCallCardOcr.parseScreen(const [], rawText);
      expect(parsed.startLocation, '중동 이치화로 용인동백점');
      expect(parsed.endLocation, '경기 성남 분당구 수내동 파크타운대림아파트');
      expect(parsed.waypoint, '죽전동');
      expect(parsed.grossFare, 29600);
    });

    test('general type1 uses top datetime for drive time not departure', () {
      const rawText = '''
19:32 5월 11일
배정 완료
배정취소 메뉴
중동
이치화로 용인동백점
죽전동 경유
경기 성남 분당구 수내동
파크타운대림아파트
100점
카드 | 확정
29,600 P
고객과 통화
''';
      final parsed = KakaoCallCardOcr.parseScreen(const [], rawText);
      expect(parsed.driveTimeHm, null);
      expect(parsed.startLocation, '중동 이치화로 용인동백점');
      expect(parsed.endLocation, '경기 성남 분당구 수내동 파크타운대림아파트');
    });

    test('general type1 ignores dotted OCR clock before addresses', () {
      const rawText = '''
19.32 5월 11일
배정 완료
배정취소 메뉴
중동
이치화로 용인동백점
경기 성남 분당구 수내동
파크타운대림아파트
카드 | 확정
29,600 P
고객과 통화
''';
      final parsed = KakaoCallCardOcr.parseScreen(const [], rawText);
      expect(parsed.driveTimeHm, null);
      expect(parsed.startLocation, '중동 이치화로 용인동백점');
      expect(parsed.endLocation, '경기 성남 분당구 수내동 파크타운대림아파트');
    });

    test('general type1 drops D1 parking label and merges two-line departure', () {
      const rawText = '''
22:49 ㅠ
배정 완료
카드 | 확정
D1
여의도동
신한은행 서여의도금융센터
서울 강동구 성내동
고객과 통화
강동구청
고객과 만날 장소 길찾기
배정취소
29,600
고객과 메시지
''';
      final parsed = KakaoCallCardOcr.parseScreen(const [], rawText);
      expect(parsed.startLocation, '여의도동 신한은행 서여의도금융센터');
      expect(parsed.endLocation, '서울 강동구 성내동 강동구청');
      expect(parsed.grossFare, 29600);
    });

    test('general type1 strips OCR-split 위치정보 footer from destination', () {
      const rawText = '''
1:19 % TT
배정 완료
카드 | 확정
문래동3가
스트롱무브
서울 양천구 신월동
강서성결행복한홈스쿨 지역아동센터
고객과 통화
고객과 만날 장소 길찾기
배정취소
고객에게 위치정 보가 공유됩니다
11,600
고객과 메시지
''';
      final parsed = KakaoCallCardOcr.parseScreen(const [], rawText);
      expect(parsed.startLocation, '문래동3가 스트롱무브');
      expect(parsed.endLocation, '서울 양천구 신월동 강서성결행복한홈스쿨 지역아동센터');
      expect(parsed.grossFare, 11600);
    });

    test('pro type2 with red banner and card fare', () {
      const rawText = '''
T 전화 배정 완료
배정취소 메뉴
배정취소 가능 잔여 시간 : 12초
동작구 노량진동 노량진수산시장
부천시원미구 상동 꿈동산신안아파트
법인 무료보험 200점
카드 | 확정
24,000 P
고객 상황실 메모
고객과 만날 장소 길찾기
출발지에 도착하시면 도착완료 해주세요.
밀어서 고객에게 도착알림
''';
      final parsed = KakaoCallCardOcr.parseScreen(const [], rawText);
      expect(parsed.startLocation, '동작구 노량진동 노량진수산시장');
      expect(parsed.endLocation, '부천시원미구 상동 꿈동산신안아파트');
      expect(parsed.grossFare, 24000);
    });

    test('general type2 cash fare with subsidy', () {
      const rawText = '''
T 전화 배정 완료
배정취소 메뉴
배정취소 가능 잔여 시간 : 15초
미추홀구 학익동 일동수산회직판장
연수구 송도동 송도글로벌파크베르디움아파트
무료보험 100점
현금 | 확정
25,000원
수익 20,000 P + 지원금 3,000P
고객 상황실 메모
고객과 만날 장소 길찾기
출발지에 도착하시면 도착완료 해주세요.
밀어서 고객에게 도착알림
''';
      final parsed = KakaoCallCardOcr.parseScreen(const [], rawText);
      expect(parsed.startLocation, '미추홀구 학익동 일동수산회직판장');
      expect(parsed.endLocation, '연수구 송도동 송도글로벌파크베르디움아파트');
      expect(parsed.grossFare, 23000);
    });

    test('general type2 destination stops before cash confirmation', () {
      const rawText = '''
T 전화 배정 완료
배정취소 메뉴
미추홀구 학익동 일동수산회직판장
연수구 송도동 송도글로벌파크베르디움아파트
25,000원
무료보험
100점
현금
| 확정
수익 20,000 P + 지원금 3,000P
''';
      final parsed = KakaoCallCardOcr.parseScreen(const [], rawText);
      expect(parsed.endLocation, '연수구 송도동 송도글로벌파크베르디움아파트');
      expect(parsed.grossFare, 23000);
    });

    test('general type2 strips fare suffix merged into destination line', () {
      const rawText = '''
T 전화 배정 완료
배정취소 메뉴
미추홀구 학익동 일동수산회직판장
연수구 송도동 송도글로벌파크베르디움아파트 25,000원
현금 | 확정
25,000원
''';
      final parsed = KakaoCallCardOcr.parseScreen(const [], rawText);
      expect(parsed.endLocation, '연수구 송도동 송도글로벌파크베르디움아파트');
    });

    test('general type2 ignores datetime meta before addresses', () {
      const rawText = '''
T 전화 배정 완료
배정취소 메뉴
19:32 5월 11일
경기 김포시 구래동 김포한강신도시
서울 강서구 방화동 서울 방화동
무료보험 100점
카드 | 확정
16,800 P
고객 상황실 메모
고객과 만날 장소 길찾기
출발지에 도착하시면 도착완료 해주세요.
밀어서 고객에게 도착알림
''';
      final parsed = KakaoCallCardOcr.parseScreen(const [], rawText);
      expect(parsed.startLocation, '경기 김포시 구래동 김포한강신도시');
      expect(parsed.endLocation, '서울 강서구 방화동');
      expect(parsed.grossFare, 16800);
    });

    test('general type2 keeps POI-only departure line', () {
      const rawText = '''
T 전화 배정 완료
배정취소 메뉴
하성 국수랑막창이랑
김포시 장기동 장기동 19
무료보험 100점
카드 | 확정
20,000 P
고객 상황실 메모
고객과 만날 장소 길찾기
출발지에 도착하시면 도착완료 해주세요.
밀어서 고객에게 도착알림
''';
      final parsed = KakaoCallCardOcr.parseScreen(const [], rawText);
      expect(parsed.startLocation, '하성 국수랑막창이랑');
      expect(parsed.endLocation, '김포시 장기동 19');
      expect(parsed.grossFare, 20000);
    });

    test('detects general type2 when situation room OCR is split', () {
      const rawText = '''
T 전화 배정 완료
배정취소
메뉴
배정취소 가능 잔여 시간 : 15초
미추홀구 학익동 일동수산회직판장
연수구 송도동 송도글로벌파크베르디움아파트
무료보험
100점
현금 | 확정
25,000원
고객
상황실
메모
고객과 만날 장소 길찾기
''';
      expect(
        KakaoCallCardOcr.detectKakaoProgram(rawText),
        KakaoCallCardOcr.programGeneral,
      );
    });

    test('detects general type2 without situation room when assignment header remains', () {
      const rawText = '''
T 전화 배정 완료
배정취소 메뉴
배정취소 가능 잔여 시간 : 12초
경기 김포시 구래동 김포한강신도시
서울 강서구 방화동 서울 방화동
무료보험 100점
카드 | 확정
16,800 P
고객과 만날 장소 길찾기
출발지에 도착하시면 도착완료 해주세요.
''';
      expect(
        KakaoCallCardOcr.detectKakaoProgram(rawText),
        KakaoCallCardOcr.programGeneral,
      );
    });

    test('detects pro type2 with corporate insurance', () {
      const rawText = '''
T 전화 배정 완료
배정취소 메뉴
동작구 노량진동 노량진수산시장
부천시원미구 상동 꿈동산신안아파트
법인 무료보험 200점
카드 | 확정
24,000 P
고객 상황실 메모
''';
      expect(
        KakaoCallCardOcr.detectKakaoProgram(rawText),
        KakaoCallCardOcr.programPro,
      );
    });

    test('alliance heuristic: score line keeps general', () {
      const rawText = '''
T 전화 배정 완료
배정취소
100점
카드 | 확정
24,000 P
고객 상황실
''';
      expect(
        KakaoCallCardOcr.refineProgramByAllianceHeuristic(
          rawText,
          const <TextBlock>[],
          KakaoCallCardOcr.programGeneral,
        ),
        KakaoCallCardOcr.programGeneral,
      );
    });

    test('alliance heuristic: no score marker becomes alliance', () {
      const rawText = '''
T 전화 배정 완료
배정취소
카드 | 확정
24,000 P
고객 메모 상황실
제휴콜
''';
      expect(
        KakaoCallCardOcr.refineProgramByAllianceHeuristic(
          rawText,
          const <TextBlock>[],
          KakaoCallCardOcr.programGeneral,
        ),
        KakaoCallCardOcr.programAlliance,
      );
    });

    test('alliance heuristic: pro unchanged', () {
      expect(
        KakaoCallCardOcr.refineProgramByAllianceHeuristic(
          '법인 무료보험 200점',
          const <TextBlock>[],
          KakaoCallCardOcr.programPro,
        ),
        KakaoCallCardOcr.programPro,
      );
    });

    test('general type1 basic two-line addresses and card fare', () {
      const rawText = '''
배정 완료
배정취소 메뉴
신원동
역전할머니맥주 고양신원점
경기 과천시 원문동
래미안슈르아파트 325동
100점
카드 | 확정
40,800 P
고객과 통화
고객과 메시지
고객과 만날 장소 길찾기
밀어서 고객에게 도착알림
''';
      final parsed = KakaoCallCardOcr.parseScreen(const [], rawText);
      expect(parsed.startLocation, '신원동 역전할머니맥주 고양신원점');
      expect(parsed.endLocation, '경기 과천시 원문동 래미안슈르아파트 325동');
      expect(parsed.grossFare, 40800);
    });

    test('card fare without P suffix after confirmation', () {
      const rawText = '''
배정 완료
배정취소 메뉴
신원동
역전할머니맥주 고양신원점
경기 과천시 원문동
래미안슈르아파트 325동
100점
카드 | 확정
40,800
고객과 통화
''';
      final parsed = KakaoCallCardOcr.parseScreen(const [], rawText);
      expect(parsed.grossFare, 40800);
    });

    test('card fare from noisy amount line', () {
      const rawText = '''
배정 완료
배정취소 메뉴
신원동
역전할머니맥주 고양신원점
경기 과천시 원문동
래미안슈르아파트 325동
카드 | 확정
40,8oo P
고객과 통화
''';
      final parsed = KakaoCallCardOcr.parseScreen(const [], rawText);
      expect(parsed.grossFare, 40800);
    });
  });

  group('Logi/Colmanner OCR regression', () {
    test('colmanner consecutive empty headers and tabular headers (천천동 531)', () {
      const rawText = '''
8:38
위치 : 여의동/ 여의도CGV 잔액 : 51,015원
고객전화
지사명 청방(청방)
고객명 윤상혁/부문장님
출발지
도착지
출도
적요
TALK
입금합계
차감합계
고객정보
서울 영등포구 여의도동
여의도동 34-8
경기 수원시장안구 천천동
천천동 531
경로거리 : 33.8km
현금 0원
(예상소요시간 : 51분)
요금 50,000원 (예상 수익금:39,526원)
//[자택:수원천천동
상황실
비단마을현대우방아파트기15동1703호]
합계 : 50,000원
예상 후물요금: 50,000원
합계 : 11,374원
예상 운행수수료 : 10,000원
예상 고용보험료 : 219원
예상 산재보험료 : 255원
/[자택:수원천천동
비단마을현대우방아파트115동1103호]
서명
고객위치 90 출도경로
킬안내
운행 시작
''';
      final parsed = LogiColmannerOcr.parseColmanner(rawText);
      expect(parsed.grossFare, 50000);
      expect(parsed.startLocation, '');
      expect(parsed.endLocation, '비단마을현대우방아파트기15동1703호] 비단마을현대우방아파트115동1103호]');
    });

    test('colmanner tabular address headers with middle noise (1000054393.png)', () {
      const rawText = '''
O1:28
위치 : 합정동/ 합정역 잔액 : 119,644원
고객전화
지사명 올타대리(글로벌대리)
고객명 **
출발지
도착지
출도
서울 마포구 합정동
합정동삼아빌딩
차감합계
적요 /
상황실
서울 강서구 화곡동
화곡화이트마사지
경로거리 : 7.4km
요금 25,000원 (예상 수익금:19,162원)
현금 25000원
연락처
(예상소요시간 : 13분)
입금합계 합계 : 0원
합계 : 6,097원
상황실
예상 운행수수료 : 5,000원
예상 고용보험료 : 110원
예상 산자보험료 : 128원
025606200
접수시간 오전이1:2
고객위치
90 출도경로
운행 시작
||
킬안내
''';
      final parsed = LogiColmannerOcr.parseColmanner(rawText);
      expect(parsed.grossFare, 25000);
      expect(parsed.startLocation, '');
      expect(parsed.endLocation, '서울 마포구 합정동삼아빌딩 서울 강서구 화곡동 화곡화이트마사지');
    });

    test('logi multiline address with detail', () {
      const rawText = '''
요금 40000원
고객 일반 일반
출발지 금촌동
시청로240
상세:경기 파주시 금촌동 425-0 시청로 240
도착지 서울 노원구
공릉동)공릉동(동일로184길63-14
''';
      final parsed = LogiColmannerOcr.parseLogi(rawText);
      expect(parsed.grossFare, 40000);
      expect(parsed.startLocation, '경기 파주시 금촌동 425-0 시청로 240 고객 일반');
      expect(parsed.endLocation, '서울 노원구 공릉동(동일로184길63-14');
    });

    test('colmanner with waypoint label', () {
      const rawText = '''
지사명 바로콜카드대리(전국대리)
고객명 ***
출발지 서울 노원구 공릉동 동일로 1000{공릉동 617-3}
즉후)경유)카드/공릉동동일로1000/
문정동639-5번지
도착지 경기 용인시수지구 상현동
상현마을현대성우2차아파트
상현마을현대성우5차
경유지 문정동 문정동 639-5
출도 경로거리 : 51.9km
요금 55,000원 (예상 수익금:43,479원)
''';
      final parsed = LogiColmannerOcr.parseColmanner(rawText);
      expect(parsed.grossFare, 55000);
      expect(parsed.startLocation, '서울 노원구 공릉동 동일로 1000');
      expect(parsed.endLocation, '경기 용인시수지구 상현동 상현마을현대성우2차아파트 상현마을현대성우5차');
      expect(parsed.waypoint, '문정동 639-5');
    });

    test('logi legal call with special markers', () {
      const rawText = r'''
운행 시작
요금
25000원
입금액
5000원
고객
법인
법인명:$$(주)우리은행(별) 인천지점/지점장/조소영
출발지
ⓓ법/$청라동마당호프 2/2
상세:인천 서구 연희동 763-4 마당
도착지
인천 부평구
삼산동)삼산동삼산타운7단지아파트
''';
      final parsed = LogiColmannerOcr.parseLogi(rawText);
      expect(parsed.grossFare, 25000);
      expect(parsed.startLocation, r'인천 서구 연희동 763-4 마당 ⓓ법 $청라동마당호프 2');
      expect(parsed.endLocation, '인천 부평구 삼산동삼산타운7단지아파트');
    });

    test('logi destination ignores customer id and keeps address lines', () {
      const rawText = '''
요금 25000원
출발지 테스트출발
상세:경기 파주시
도착지
고객 D 8111
인천 부평구
삼산동)삼산동삼산타운7단지아파트
''';
      final parsed = LogiColmannerOcr.parseLogi(rawText);
      expect(parsed.grossFare, 25000);
      expect(parsed.startLocation, '경기 파주시');
      expect(parsed.endLocation, '인천 부평구 삼산동삼산타운7단지아파트');
    });

    test('logi fare from noisy amount line', () {
      const rawText = '''
요금
25ooo원
출발지 A
도착지 B
''';
      final parsed = LogiColmannerOcr.parseLogi(rawText);
      expect(parsed.grossFare, 25000);
    });

    test('logi three-line departure with one-line destination after label', () {
      const rawText = '''
요금 25000원
출발지 서울 강남구 역삼동
역삼역 2번 출구
상세:서울 강남구 역삼동 123-4
도착지
경기 성남시 분당구 정자동
고객 D 8111
''';
      final parsed = LogiColmannerOcr.parseLogi(rawText);
      expect(
        parsed.startLocation,
        '서울 강남구 역삼동 123-4',
      );
      expect(parsed.endLocation, '경기 성남시 분당구 정자동');
    });

    test('logi two-line departure with destination before label', () {
      const rawText = '''
요금 25000원
출발지 서울 강남구 역삼동
역삼역 2번 출구
경기 성남시 분당구 정자동
도착지
고객 D 8111
''';
      final parsed = LogiColmannerOcr.parseLogi(rawText);
      expect(parsed.startLocation, '서울 강남구 역삼동 역삼역 2번 출구');
      expect(parsed.endLocation, '경기 성남시 분당구 정자동');
    });

    test('logi departure only after labels with trailing destination line', () {
      const rawText = '''
요금 25000원
출발지
도착지
서울 강남구 역삼동
역삼역 2번 출구
상세:서울 강남구 역삼동 123-4
경기 성남시 분당구 정자동
고객 D 8111
''';
      final parsed = LogiColmannerOcr.parseLogi(rawText);
      expect(
        parsed.startLocation,
        '서울 강남구 역삼동 123-4',
      );
      expect(parsed.endLocation, '경기 성남시 분당구 정자동');
    });

    test('colmanner two-line departure with three-line destination', () {
      const rawText = '''
지사명 테스트지사
고객명 ***
출발지 경기 부천시원미구 중동 1134-5
굿모닝로얄프라자
도착지 경기 부천시오정구 여월동 7-50
여월동경기부천시오정구여월동7-50
법]부천여월.여월동7-50
출도 경로거리 : 20.5km
(예상소요시간 : 31분)
요금 35,000원 (예상 수익금:27,667원)
''';
      final parsed = LogiColmannerOcr.parseColmanner(rawText);
      expect(
        parsed.startLocation,
        '경기 부천시원미구 중동 1134-5 굿모닝로얄프라자',
      );
      expect(
        parsed.endLocation,
        '경기 부천시오정구 여월동 7-50 여월동 경기 부천여월',
      );
    });

    test('colmanner three-line departure with two-line destination', () {
      const rawText = '''
지사명 테스트지사
고객명 ***
출발지 경기 수원시장안구 영화동
킥보드x)즉후)카드/영화동
392-4예전각설렁탕
경기 광명시 소하동 1289
도착지 소하동휴먼시아304동
법]광명소하.휴먼시아304동
출도 경로거리 : 20.5km
요금 35,000원 (예상 수익금:27,667원)
''';
      final parsed = LogiColmannerOcr.parseColmanner(rawText);
      expect(
        parsed.startLocation,
        '경기 수원시장안구 영화동 392-4예전각설렁탕',
      );
      expect(
        parsed.endLocation,
        '경기 광명시 소하동 1289 광명소하 휴먼시아304동',
      );
    });

    test('colmanner long multiline with special symbols', () {
      const rawText = '''
지사명 드라이버인스타법인(AG콜센터)
고객명 LG전자마곡[여환국]연구위원
출발지 서울 강서구 마곡동 LG사이언스파크 ISC
⊙스타
마곡.LG사이언스파크ISC
도착지 경기 용인시기흥구 중동
성산마을신영지웰아파트 3005동
법]용인중동.동백신영지웰3005동
출도 경로거리 : 59.9km
요금 50,000원 (예상 수익금:39,526원)
현금 0원
''';
      final parsed = LogiColmannerOcr.parseColmanner(rawText);
      expect(parsed.grossFare, 50000);
      expect(parsed.startLocation, '서울 강서구 마곡동 LG사이언스파크 ISC ⊙스타');
      expect(parsed.endLocation, '경기 용인시기흥구 중동 성산마을신영지웰아파트 용인중동 동백신영지웰3005동');
    });

    test('colmanner cash call keeps fare from 요금 line', () {
      const rawText = '''
지사명 주)영암.스마트쌍둥이(네트워크)
고객명 ***
출발지 경기 부천시원미구 중동 중동 1134-5
굿모닝로얄프라자
도착지 경기 부천시오정구 여월동 여월동 7-50
여월동경기부천시오정구여월동7-50
출도 경로거리 : 0km
(예상소요시간 : 13분)
적요 앱콜고객/
요금 13,000원 (예상 수익금:10,276원)
현금 13000원
입금합계 합계 : 0원
차감합계 합계 : 3,624원
''';
      final parsed = LogiColmannerOcr.parseColmanner(rawText);
      expect(parsed.grossFare, 13000);
      expect(parsed.startLocation, '경기 부천시원미구 중동 1134-5 굿모닝로얄프라자');
      expect(parsed.endLocation, '경기 부천시오정구 여월동 7-50 여월동 경기');
    });

    test('colmanner multiline with emoji and special symbols', () {
      const rawText = '''
지사명 천사프리미엄2(AG콜센터)
고객명 김성철 상무
출발지 서울 영등포구 여의도동 CCMM빌딩
🌟천사
정장)비흡연)여의도.CCMM 지하5층
도착지 경기 용인시수지구 신봉동
신봉마을LG자이1차아파트
법]용인신봉.신봉마을자이1차
출도 경로거리 : 36.3km
요금 50,000원 (예상 수익금:39,526원)
현금 0원
입금합계 합계 : 50,000원
예상 후불요금 : 50,000원
''';
      final parsed = LogiColmannerOcr.parseColmanner(rawText);
      expect(parsed.grossFare, 50000);
      expect(parsed.startLocation, '서울 영등포구 여의도동 CCMM빌딩 🌟천사 비흡연 여의도.CCMM');
      expect(parsed.endLocation, '경기 용인시수지구 신봉동 신봉마을LG자이1차아파트 용인신봉 신봉마을자이1차');
    });

    test('colmanner destination ignores customer meta and keeps address lines', () {
      const rawText = '''
요금 35000원
출발지 테스트출발
도착지
고객 D 8111
경기 광명시 소하동
소하동휴먼시아304동
출도 경로거리 : 20.5km
''';
      final parsed = LogiColmannerOcr.parseColmanner(rawText);
      expect(parsed.grossFare, 35000);
      expect(parsed.startLocation, '테스트출발');
      expect(parsed.endLocation, '경기 광명시 소하동휴먼시아304동');
    });

    test('logi ignores 적요 경유 and strips ui tokens', () {
      const rawText = '''
요금 50000원
출발지
도착지
대기,경유 발생시 종료후 상황실연락
상세:서울 영등포구 여의도동 20-0
LG트윈타워
인천 연수구
출발지
송도동)인천송도동.더샵마스터뷰1단지
지도
완료
배차
취소
''';
      final parsed = LogiColmannerOcr.parseLogi(rawText);
      expect(parsed.waypoint, '');
      expect(parsed.startLocation, '서울 영등포구 여의도동 20-0 LG트윈타워');
      expect(parsed.endLocation, '인천 연수구 송도동 더샵마스터뷰1단지');
    });

    test('logi ignores 출발지 도착 pickup banner between 인천 and trailing 송도', () {
      const rawText = '''
요금 50000원
출발지
도착지
상세:서울 영등포구 여의도동 20-0
LG트윈타워
인천 연수구
출발지 도착(19분 35초)
출발지
송도동)인천송도동.더샵마스터뷰1단지
지도
완료
배차
''';
      final parsed = LogiColmannerOcr.parseLogi(rawText);
      expect(parsed.startLocation, contains('여의도'));
      expect(parsed.startLocation, contains('LG트윈'));
      expect(parsed.endLocation, contains('송도'));
    });

    test('logi splits detail departure and destination before ui', () {
      const rawText = '''
요금 50000원
출발지
도착지
상세:서울 영등포구 여의도동 23-5
한화투자증권 본사
출발지
지도
인천 서구 청라동)인천청라동+청라한양수자 인레이크블루A
완료
배차
취소
''';
      final parsed = LogiColmannerOcr.parseLogi(rawText);
      expect(parsed.startLocation, '서울 영등포구 여의도동 23-5 한화투자증권 본사');
      expect(parsed.endLocation, '인천 서구 인천청라동 청라한양수자 인레이크블루A');
    });

    test('logi menu header 도착지 + trailing block (user repro 광명→부천)', () {
      const rawText = r'''
00:05 00:49)
운행 시작
이용개시번호
요금
입금액
고객
메모
적요
전화
전화2
출발지
도착지
고객ID
오더번호
차량번호
경로
안내
92500093291
17분 31초 남음
30000
6000
일반 일반
0508-5068-8499
광명KTX역
[대표연합대리 010-4519-4599 00:02]
고객과의 거리: 216미터
상세:경기 광명시 일직동 276-8
광명역(15447788)
0118
1334363576
출발지
지도
경기 부천시 중동)부천신중동역푸르지오시티
완료
처리
운행시작연기
배차
취소
tl34
갱신
서명
|||
전화
전화
닫기''';
      final parsed = LogiColmannerOcr.parseLogi(rawText);
      expect(parsed.startLocation, contains('광명시'));
      expect(parsed.startLocation, anyOf(contains('광명역'), contains('광명KTX')));
      expect(parsed.endLocation, contains('부천시'));
      expect(parsed.endLocation, contains('푸르지오'));
      expect(parsed.grossFare, 30000);
    });

    test('logi gross fare ignores 입금액 stack order (6000 before 30000)', () {
      const rawText = '''
요금
입금액
17분 31초 남음
6000
30000
일반 일반
출발지
도착지
''';
      expect(LogiColmannerOcr.parseLogi(rawText).grossFare, 30000);
    });

    test('logi gross fare inferred from fee-only OCR (6000 -> 30000)', () {
      const rawText = '''
요금
입금액
고객
메모
92500093291
17분 31초 남음
6000
일반 일반
0508-5068-8499
광명KTX역
''';
      expect(LogiColmannerOcr.parseLogi(rawText).grossFare, 30000);
    });

    test('logi gross fare inferred from fee-only OCR (5000 -> 25000)', () {
      const rawText = '''
요금
입금액
18분 13초 남음
5000
일반 왕단골
출발지 A
''';
      expect(LogiColmannerOcr.parseLogi(rawText).grossFare, 25000);
    });

    test('logi lone gross amount is not multiplied (25000 stays)', () {
      const rawText = '''
요금
입금액
25000
18분 13초 남음
일반 일반
''';
      expect(LogiColmannerOcr.parseLogi(rawText).grossFare, 25000);
    });

    test('logi trims won misread on deposit (140002 -> 14000)', () {
      expect(parseLogiFareFromOcrText('140002'), 14000);
      expect(parseLogiFareFromOcrText('140002!'), 14000);
      expect(parseLogiFareFromOcrText('14002'), 14000);
    });

    test('logi fare I0000 OCR reads as 70000', () {
      expect(parseLogiFareFromOcrText('I0000'), 70000);
    });

    test('logi 서린빌딩 card: fare, departure 상세, destination 푸르지오', () {
      const rawText = r'''
요금
입금액
고객
I0000
17분 57초 남음
140002
법인
(e|I5,000/65,000/N/A)
경)서린동+SK서린빌딩B4
인천 연수구 송도동)신림역/
출발지
운행시작연기
지도
상세:서울 종로구 서린동 99-0 서린동 99
서명
완료
인천송도동+푸르지오월드마크2단지A202동
처리
''';
      final parsed = LogiColmannerOcr.parseLogi(rawText);
      expect(parsed.grossFare, 70000);
      expect(parsed.startLocation, '서울 종로구 서린동 99-0');
      expect(parsed.endLocation, contains('송도'));
      expect(parsed.endLocation, contains('푸르지오'));
      expect(parsed.endLocation, '인천 연수구 송도동 신림역 인천송도동 푸르지오월드마크2단지A202동');
    });

    test('logi collects address after mid-card 출발지 and 지도 labels', () {
      const rawText = '''
요금 30000원
출발지
도착지
상세:경기 테스트시 출발동 1-1
건축물명
출발지
지도
경기 테스트시 도착동)도착빌딩
완료
''';
      final p = LogiColmannerOcr.parseLogi(rawText);
      expect(p.startLocation, contains('출발동'));
      expect(p.endLocation, contains('도착동'));
    });

    test('logi 상세+목동 후 마포 도착 (user repro 등촌→마포)', () {
      const rawText = r'''
23:18 iT
운행 시작
요금
입금액
고객
메모
적요
전화
전화2
출발지
도착지
고객D
오더번호
차량번호
경로
안내
30000!
19분 20초 남음
6000
일반 40
[UE하나로(주)HnH 02-3706-1004
0508-5067-6088
23:09] 현금0.5 마일후불2.5 경유:등촌초교
고객과의 거리: 264미터
등존역 금별맥주>등존초교
6512
13344304049
출발지
지도
상세:서울 양천구 목동 609-24 금별맥주
등촌역점
서울 마포구 중동)마포중동 건영월드컵@
완료
운행시작연기
처리
서명
배차
취소
갱신
전화
전화
닫기''';
      final parsed = LogiColmannerOcr.parseLogi(rawText);
      expect(parsed.startLocation, contains('양천구'));
      expect(parsed.startLocation, contains('목동'));
      expect(parsed.endLocation, contains('마포구'));
      expect(parsed.endLocation, contains('건영'));
      expect(parsed.grossFare, 30000);
    });

    test('colmanner keeps first admin departure line after label', () {
      const rawText = '''
출발지 천사
출도
적요
도착지 후곡마을14단지아파트
경기 수원시팔달구 인계동 경기아트센터
정장)수원인계.경기아트센터게이트1
경기 고양시일산서구 일산동
법]일산후곡마을14단지
출도 경로거리 : 73.나km
요금 75,000원
''';
      final parsed = LogiColmannerOcr.parseColmanner(rawText);
      expect(parsed.startLocation, '경기 수원시팔달구 인계동');
      expect(parsed.endLocation, '경기 아트센터 수원인계 경기 고양시일산서구 일산동 일산후곡마을14단지');
    });

    test('colmanner strips route distance from destination', () {
      const rawText = '''
출발지
도착지
인천 연수구 송도동
즉후)워시갤럭시
경기 화성시 병점동
화성시 병점동 105-1
출도 경로거리 : Okm
요금 50,000원
''';
      final parsed = LogiColmannerOcr.parseColmanner(rawText);
      expect(parsed.startLocation, '인천 연수구 송도동 워시갤럭시');
      expect(parsed.endLocation, '경기 화성시 병점동 105-1');
    });

    test('colmanner 출도 only row after 도착지 label still collects 주소 블록', () {
      const rawText = '''
1:33
위치: 중3동/ 계남고가사거리 잔액 : 312,047원
R 고객전화
지사명 주)영암.스마트쌍둥이(L네트워크)
고객명 ***
출발지
도착지
출도
경기 부천시원미구 중동 중동 1134-5
굿모닝로얄프라자
경기 부천시오정구 여월동 여월동 7-50
차감합계
경로거리 : ㅇkm
요금 13,000원 (예상 수익금:10,276원)
''';
      final parsed = LogiColmannerOcr.parseColmanner(rawText);
      expect(parsed.startLocation, '');
      
      expect(parsed.endLocation, contains('오정구'));
      expect(parsed.endLocation, contains('여월동'));
      expect(parsed.grossFare, 13000);
    });

    test('colmanner Case 12: 도화동1009 removes memo lines and processes correctly', () {
      const rawText = '''
위치 : 도화동/ 도화동1009 잔액 : 85,947원
고객전화
지사명 천사스마트(AG콜센터)
고객명 **
출발지 천사
출도
적요
도착지
인천 미추홀구 도화동
입금합계
차감합계
인천도화동1009 2-2
자택 108동 절대비흡연 전동휠킥보드절대금지
경로거리 : ㅇkm
요금 12,000원 (예상 수익금:9,289원)
현금 0원
''';
      final parsed = LogiColmannerOcr.parseColmanner(rawText);
      expect(parsed.startLocation, '');
      expect(parsed.endLocation, '인천 미추홀구 도화동');
      expect(parsed.grossFare, 12000);
    });

    test('colmanner Case 3: 병점동 705-1 filters 5OK payment text and preserves address', () {
      const rawText = '''
위치: 송도2동/ 투모로우시티역 잔액 : 87,821원
고객전화
지사명 서븐콜대리운전(S콜센터정산)
고객명 **
출발지
도착지
출도
인천 연수구 송도동
즉후)워시갤럭시
입금합계
차감합계
경기 화성시 병점동
그개저비
화성시 병점동 705-1
경로거리 : Okm
(예상소요시간 : 44분)
적요 대리리운전 편도요금/어플접수>출,도착지
후불5OK]완료20분후입금}카드결재
요금 50,000원 (여상 수익금:39.526원)
현금 0원
''';
      final parsed = LogiColmannerOcr.parseColmanner(rawText);
      expect(parsed.startLocation, '인천 연수구 송도동 워시갤럭시');
      expect(parsed.endLocation, '경기 화성시 병점동 705-1');
      expect(parsed.grossFare, 50000);
    });

    test('colmanner tolerates OCR spacing on 출도경로거리 stop line', () {
      const rawText = '''
출발지
도착지
서울 강남구 역삼동
건물A
경기 수원시 팔달구 행궁동
행궁동 1-1
출 도경로거리 : 40km
요금 45,000원 (예상 수익금:35,000원)
''';
      final parsed = LogiColmannerOcr.parseColmanner(rawText);
      expect(parsed.startLocation, contains('역삼'));
      expect(parsed.endLocation, contains('수원'));
      expect(parsed.endLocation, isNot(contains('40km')));
      expect(parsed.grossFare, 45000);
    });

    test('colmanner 메트릭스전자담배: no 출발지 label, keep 원미구 head and full 여월 destination', () {
      const rawText = '''
지사명 메트릭스전자담배(테스트)
고객명 ***
경기 부천시원미구 중동 즉후)후불)메트릭스전자담배입구
도착지 경기 부천시오정구 여월동 여월동 7-50
출도 경로거리 : 20.5km
요금 13,000원 (예상 수익금:10,276원)
''';
      final parsed = LogiColmannerOcr.parseColmanner(rawText);
      expect(parsed.startLocation, contains('부천시원미구'));
      expect(parsed.startLocation, contains('후불'));
      expect(parsed.startLocation.startsWith('후불'), isFalse);
      expect(parsed.endLocation, contains('오정구'));
      expect(parsed.endLocation, contains('여월'));
      expect(parsed.endLocation.endsWith('/0'), isFalse);
      expect(parsed.grossFare, 13000);
    });

    test('colmanner 금정동: no 도착지 label, second 경기+군포시 splits after 킥보드 noise', () {
      const rawText = '''
지사명 테스트
고객명 ***
출발지 경기 의왕시 장항동 710-1 킥보드x)카/즉후)경기 군포시 금정동 710-2
출도 경로거리 : 12km
요금 15,000원 (예상 수익금:11,800원)
''';
      final parsed = LogiColmannerOcr.parseColmanner(rawText);
      expect(parsed.startLocation, contains('의왕시'));
      expect(parsed.startLocation, contains('장항동'));
      expect(parsed.startLocation, isNot(contains('군포시')));
      expect(parsed.startLocation, isNot(contains('금정동')));
      expect(parsed.endLocation, contains('군포시'));
      expect(parsed.endLocation, contains('금정동'));
      expect(parsed.endLocation, contains('710-2'));
    });
  });

  group('Kakao pro OCR regression', () {
    test('pro keeps second departure line with destination', () {
      const rawText = '''
배정 완료
카드 | 확정
고객
여의도동
백원
인천 중구 중산동
스카이시티자이아파트
55,800
200점
''';
      final parsed = KakaoCallCardOcr.parseScreen(const [], rawText);
      expect(parsed.startLocation, '여의도동 백원');
      expect(parsed.endLocation, '인천 중구 중산동 스카이시티자이아파트');
      expect(parsed.grossFare, 55800);
    });

    test('pro fare ignores embedded address digits', () {
      const rawText = '''
배정 완료
카드 | 확정
고객
광주시 능평로156번길 27
서울 강남구 신사동
쉐이크섹 청담점
60,800
200점
''';
      final parsed = KakaoCallCardOcr.parseScreen(const [], rawText);
      expect(parsed.startLocation, '광주시 능평로156번길 27');
      expect(parsed.endLocation, '서울 강남구 신사동 쉐이크섹 청담점');
      expect(parsed.grossFare, 60800);
    });
  });

  group('Kakao general OCR regression', () {
    test('strips customer call guidance from destination', () {
      const rawText = '''
배정 완료
카드 | 확정
서대문구 남가좌동 210-1
김포시 풍무동 당곡마을 3단지월드메르디앙아파
출발지에 도착하시면 도착완료 해주세요.
28,000
''';
      final parsed = KakaoCallCardOcr.parseScreen(const [], rawText);
      expect(parsed.startLocation, '서대문구 남가좌동 210-1');
      expect(parsed.endLocation, '김포시 풍무동 당곡마을 3단지월드메르디앙아파');
    });
  });

  group('Logi export regression', () {
    test('keeps detail block after customer meta between empty labels', () {
      const rawText = '''
요금 30000원
출발지
도착지
고객ID
오더번호
상세:경기 광명시 일직동 276-8
광명역(15447788)
출발지
지도
경기 부천시 중동)부천신중동역푸르지오시티
''';
      final parsed = LogiColmannerOcr.parseLogi(rawText);
      expect(parsed.startLocation, '경기 광명시 일직동 276-8 광명역(1 8');
      expect(parsed.endLocation, '경기 부천시 부천신중동역푸르지오시티');
    });
  });

  group('Tmap OCR regression', () {
    test('in-progress card screen parsing', () {
      const rawText = '''
고객센터
운행중
사고신고
안양시 동안구 평촌동 932 토니치킨
화성시 효행구 봉담읍 674 우방아이유쉘1단지 상가동
T 티맵으로 길안내
96%의 티맵 고객이 선호!
실수익 24,800P
운행완료
''';
      final parsed = TmapTripDetailOcr.tryParse(rawText);
      expect(parsed, isNotNull);
      expect(parsed!.startAddress, '안양시 동안구 평촌동 932 토니치킨');
      expect(parsed.endAddress, '화성시 효행구 봉담읍 674 우방아이유쉘1단지 상가동');
      expect(parsed.grossFare, 24800);
    });

    test('in-progress card screen with multiline start, end, waypoint and user real ocr', () {
      const rawText = '''
22:52 54m TALK
고객센터
운행중
부천시 원미구 중동 1257
짝궁노래바
김포시 풍무동 936
풍무센트럴푸르지오아파트15 전기차충전소
T 티맵으로 길안내
소사고신고
실수익 24,000P
운행완료
54m
677m
''';
      final parsed = TmapTripDetailOcr.tryParse(rawText);
      expect(parsed, isNotNull);
      expect(parsed!.startAddress, '부천시 원미구 중동 1257 짝궁노래바');
      expect(parsed.endAddress, '김포시 풍무동 936 풍무센트럴푸르지오아파트15 전기차충전소');
      expect(parsed.waypoint, null);
      expect(parsed.grossFare, 24000);
      expect(parsed.driveStartTimeHm, '22:52');
    });

    test('in-progress card screen with multiline start, waypoint, end and fare', () {
      const rawText = '''
고객센터
운행중
사고신고
부천시 원미구 중동 1257
짝궁노래바
인천 계양구 작전동 123
작전동경유지
김포시 풍무동 936
풍무센트럴푸르지오아파트15 전기차충전소
T 티맵으로 길안내
실수익 24,000P
''';
      final parsed = TmapTripDetailOcr.tryParse(rawText);
      expect(parsed, isNotNull);
      expect(parsed!.startAddress, '부천시 원미구 중동 1257 짝궁노래바');
      expect(parsed.waypoint, '인천 계양구 작전동 123 작전동경유지');
      expect(parsed.endAddress, '김포시 풍무동 936 풍무센트럴푸르지오아파트15 전기차충전소');
      expect(parsed.grossFare, 24000);
    });

    test('tmap trip detail vertical label split (방배동 니나노 분식 -> 평촌동 부림로 34)', () {
      const rawText = '''
23:01
운행번호
44963373
운행일자 2026.11.6 (금) 22:26 ~ 23:07
출발
도착
서울 서초구 방배동 니나노 분식
실수익 25,600P
보험사
운행 상세 정보
경기 안양시 동안구 평촌동 경기 안양시 동안구 부림로 34
보험종류 TMAP 대리 보험
DB손해보험
A 사고 접수
93
''';
      final parsed = TmapTripDetailOcr.tryParse(rawText);
      expect(parsed, isNotNull);
      expect(parsed!.startAddress, '서울 서초구 방배동 니나노 분식');
      expect(parsed.endAddress, '경기 안양시 동안구 평촌동 경기 안양시 동안구 부림로 34');
      expect(parsed.grossFare, 25600);

      // 실기기처럼 blocks의 Y좌표가 어긋나 출발~도착 사이에 두 주소가 모두 들어가는 경우도 방어 검증
      TextBlock blk(String text, double top) => TextBlock(
            text: text,
            lines: const [],
            boundingBox: Rect.fromLTWH(0, top, 100, 20),
            recognizedLanguages: const [],
            cornerPoints: const [],
          );
      final parsedWithBlocks = TmapTripDetailOcr.tryParse(
        rawText,
        blocks: [
          blk('운행번호\n44963373', 10),
          blk('운행일자 2026.11.6 (금) 22:26 ~ 23:07', 30),
          blk('출발', 50),
          blk('서울 서초구 방배동 니나노 분식', 52),
          blk('경기 안양시 동안구 평촌동 경기 안양시 동안구 부림로 34', 68),
          blk('도착', 70),
          blk('실수익 25,600P', 90),
          blk('보험사', 110),
        ],
      );
      expect(parsedWithBlocks, isNotNull);
      expect(parsedWithBlocks!.startAddress, '서울 서초구 방배동 니나노 분식');
      expect(parsedWithBlocks.endAddress, '경기 안양시 동안구 평촌동 경기 안양시 동안구 부림로 34');
      expect(parsedWithBlocks.grossFare, 25600);
    });

    test('tmap trip detail strips withholding tax and cash guidance from destination (마곡동 -> 본오동 963-9)', () {
      const rawText = '''
01:55 T
운행번호
44520721
출발
ZEUS
운행일자 2026.10.25 (일) 00:47 ~ 01:33
도착
서울 강서구 마곡동 902탭하우스 마곡발산점
실수익 36,000P
L 보너스 4,000P 포함
보험사
운행 상세 정보
경기 안산시 상록구 본오동 경기 안산시 상록구 본오동 963-9
(원천세 3.3% 제외 후 지급)
고객에게 받은 현금은 40,000원 입니다.
보험종류 TMAP 대리 보험
DB손해보험
B 93
A 사고 접수
''';
      final parsed = TmapTripDetailOcr.tryParse(rawText);
      expect(parsed, isNotNull);
      expect(parsed!.startAddress, '서울 강서구 마곡동 902탭하우스 마곡발산점');
      expect(parsed.endAddress, '경기 안산시 상록구 본오동 경기 안양시'.isEmpty ? '' : '경기 안산시 상록구 본오동 경기 안산시 상록구 본오동 963-9');
      expect(parsed.grossFare, 36000);
    });

    test('tmap trip detail all labels stacked at top with blocks scrambling (관양동 안양시의회 -> 백석동 동문굿모닝)', () {
      const rawText = '''
01:27 T.
운행번호
44978374
운행일자 2026.11.7 (토) 00:44 ~ 01:27
출발
도착
실수익
보험사
경기 안양시 동안구 관양동 안양시의회
운행 상세 정보
28,800P
보험종류 TMAP 대리 보험
경기 고양시 일산동구 백석동 동문굿모닝 힐2차 202동주차장
DB손해보험
505 92
A사고 접수
''';
      TextBlock blk(String text, double top) => TextBlock(
            text: text,
            lines: const [],
            boundingBox: Rect.fromLTWH(0, top, 100, 20),
            recognizedLanguages: const [],
            cornerPoints: const [],
          );
      final parsed = TmapTripDetailOcr.tryParse(
        rawText,
        blocks: [
          blk('출발', 50),
          blk('경기 고양시 일산동구 백석동 동문굿모닝 힐2차 202동주차장', 55),
          blk('도착', 60),
          blk('보험사', 65),
          blk('실수익', 70),
          blk('28,800P', 75),
        ],
      );
      expect(parsed, isNotNull);
      expect(parsed!.startAddress, '경기 안양시 동안구 관양동 안양시의회');
      expect(parsed.endAddress, '경기 고양시 일산동구 백석동 동문굿모닝 힐2차 202동주차장');
      expect(parsed.grossFare, 28800);
    });

    test('tmap trip detail 3-match guard when departure has jibun+road double address', () {
      const rawText = '''
23:01
운행번호
44963399
운행일자 2026.11.6 (금) 22:26 ~ 23:07
출발
도착
경기 안양시 동안구 평촌동 경기 안양시 동안구 부림로 34
실수익 25,600P
보험사
운행 상세 정보
서울 서초구 방배동 니나노 분식
보험종류 TMAP 대리 보험
DB손해보험
A 사고 접수
''';
      final parsed = TmapTripDetailOcr.tryParse(rawText);
      expect(parsed, isNotNull);
      expect(parsed!.startAddress, '경기 안양시 동안구 평촌동 경기 안양시 동안구 부림로 34');
      expect(parsed.endAddress, '서울 서초구 방배동 니나노 분식');
      expect(parsed.grossFare, 25600);
    });

    test('tmap driving start time fallback from first 3 lines', () {
      const rawText = '''
15:35
티맵으로 길안내
운행상세정보
실수익 24,800P
출발지 서울 종로구
도착지 경기 성남시
운행일자 2026.05.18
''';
      final parsed = TmapTripDetailOcr.tryParse(rawText);
      expect(parsed, isNotNull);
      expect(parsed!.driveStartTimeHm, '');
    });
  });

  group('New OCR improvements regression tests', () {
    test('Kakao rating score 96l100/96/100/96% ignored, fare correctly parsed as 11,600', () {
      const rawText = '''
배정 완료
배정취소 메뉴
문래동3가
스트롱무브
서울 양천구 신월동
강서성결행복한홈스쿨 지역아동센터
96l100
카드 | 확정
11,600 P
고객과 통화
''';
      final parsed = KakaoCallCardOcr.parseScreen(const [], rawText);
      expect(parsed.grossFare, 11600);
    });

    test('Kakao waypoint cleans standalone Q noise', () {
      const rawText = '''
배정 완료
배정취소 메뉴
출발지
풍무동 Q 경유
도착지
100점
카드 | 확정
15,000 P
''';
      final parsed = KakaoCallCardOcr.parseScreen(const [], rawText);
      expect(parsed.waypoint, '풍무동');
    });

    test('Kakao waypoint: OO동 경유 Q after 카드 확정 still parsed (not cut by payment index)', () {
      const rawText = '''
23:48 규T
배정 완료
카드 확정
TALK
사우동
해원
고객과 통화
풍무동 경유 Q
경기 고양 일산동구 백석동
효성레제스오피스텔
고객과 만날 장소 길찾기
28,800
''';
      final parsed = KakaoCallCardOcr.parseScreen(const [], rawText);
      expect(parsed.waypoint, '풍무동');
      expect(parsed.startLocation, contains('사우동'));
      expect(parsed.endLocation, contains('백석동'));
    });

    test('Colmanner full OCR: 합정 삼아빌딩→화곡, 하단 합계·예상 수수료 줄이 도착지에 붙지 않음', () {
      const rawText = '''
O1:28
위치 : 합정동/ 합정역 잔액 : 119,644원
고객전화
지사명 올타대리(글로벌대리)
고객명 **
출발지
도착지
출도
서울 마포구 합정동
합정동삼아빌딩
차감합계
적요 /
상황실
서울 강서구 화곡동
화곡화이트마사지
경로거리 : 7.4km
요금 25,000원 (예상 수익금:19,162원)
현금 25000원
연락처
(예상소요시간 : 13분)
입금합계 합계 : 0원
합계 : 6,097원
상황실
예상 운행수수료 : 5,000원
예상 고용보험료 : 110원
예상 산자보험료 : 128원
025606200
접수시간 오전이1:2
고객위치
90 출도경로
운행 시작
||
킬안내
''';
      final parsed = LogiColmannerOcr.parseColmanner(rawText);
      expect(parsed.grossFare, 25000);
      expect(parsed.startLocation, '');
      
      expect(parsed.endLocation, contains('화곡'));
      expect(parsed.endLocation, contains('화이트'));
      expect(parsed.endLocation, isNot(contains('합계')));
      expect(parsed.endLocation, isNot(contains('6097')));
      expect(parsed.endLocation, isNot(contains('예상 운행')));
      expect(parsed.endLocation, isNot(contains('운행수수료')));
    });

    /// OCR이 마사지 줄과 하단 정산 줄을 한 줄로 붙이는 경우
    test('Colmanner: 도착 POI 줄에 합계·예상 수수료가 붙어도 도착지만 남김', () {
      const rawText = '''
출발지
도착지
출도
서울 마포구 합정동
합정동삼아빌딩
서울 강서구 화곡동 화곡화이트마사지 합계 : 6,097원 예상 운행수수료 : 5,000원
경로거리 : 7.4km
요금 25,000원
''';
      final parsed = LogiColmannerOcr.parseColmanner(rawText);
      expect(parsed.endLocation, contains('화곡'));
      expect(parsed.endLocation, contains('마사지'));
      expect(parsed.endLocation, isNot(contains('합계')));
      expect(parsed.endLocation, isNot(contains('6097')));
      expect(parsed.endLocation, isNot(contains('운행수수료')));
      expect(parsed.endLocation, isNot(contains('5,000')));
    });

    test('Colmanner starting point strips "카" payment abbreviation', () {
      const rawText = '''
출발지 백석동 "카" 일산백석동양천리양꼬치
도착지 서울 마포구
요금 15,000원
''';
      final parsed = LogiColmannerOcr.parseColmanner(rawText);
      expect(parsed.startLocation, '일산백석동양천리양꼬치');
    });

    test('Colmanner waypoint resolves "그47-7" to "747-7"', () {
      const rawText = '''
출발지 서울
도착지 경기
경유지 그47-7
요금 20,000원
''';
      final parsed = LogiColmannerOcr.parseColmanner(rawText);
      expect(parsed.waypoint, '747-7');
    });

    test('Colmanner start point strips "동 n후", "n후" prefix and removes situation room noise', () {
      const rawText = '''
출발지 동 n후 합정동 삼아빌딩
도착지 서울 강서구 화곡동 화곡화이트마사지
상황실 연락처 고객전화
요금 25,000원
''';
      final parsed = LogiColmannerOcr.parseColmanner(rawText);
      expect(parsed.startLocation, '합정동 삼아빌딩');
      expect(parsed.endLocation, '서울 강서구 화곡동 화곡화이트마사지');
    });

    test('Colmanner waypoint correctly parses "장지동" and ignores situation room variable warning', () {
      const rawText = '''
출발지 서울
도착지 경기
경유변동시 상황실 연락 바람 경유지 장지동
요금 30,000원
''';
      final parsed = LogiColmannerOcr.parseColmanner(rawText);
      expect(parsed.waypoint, '장지동');
    });

    test('Logi waypoint strips "고객과의" distance metadata to keep "등촌초교"', () {
      const rawText = '''
요금 20000원
출발지 서울
도착지 경기
[UE하나로 23:09] 현금0.5 마일후불2.5 경유:등촌초교 고객과의 거리: 264미터
''';
      final parsed = LogiColmannerOcr.parseLogi(rawText);
      expect(parsed.waypoint, '등촌초교');
    });

    test('Carrier status-bar noise: detects SKT/KT/LGU+ while preserving real SKT/KT buildings', () {
      expect(isCarrierStatusBarNoiseLine('SKT'), isTrue);
      expect(isCarrierStatusBarNoiseLine('SKT 5G'), isTrue);
      expect(isCarrierStatusBarNoiseLine('SKT 오전 1:20'), isTrue);
      expect(isCarrierStatusBarNoiseLine('SKT 23:15'), isTrue);
      expect(isCarrierStatusBarNoiseLine('SKT T전화'), isTrue);
      expect(isCarrierStatusBarNoiseLine('SKTelecom LTE 85%'), isTrue);
      expect(isCarrierStatusBarNoiseLine('KT 5G'), isTrue);
      expect(isCarrierStatusBarNoiseLine('LG U+ LTE'), isTrue);

      // 실제 건물/상호명은 절대 필터링되지 않아야 함
      expect(isCarrierStatusBarNoiseLine('서울 중구 을지로2가 SKT타워'), isFalse);
      expect(isCarrierStatusBarNoiseLine('SKT 대리점'), isFalse);
      expect(isCarrierStatusBarNoiseLine('서울 종로구 KT광화문빌딩'), isFalse);

      expect(stripCarrierStatusNoiseTokens('SKT 서울 강남구 역삼동 123'), '서울 강남구 역삼동 123');
      expect(stripCarrierStatusNoiseTokens('SKT 5G 경기 성남시 분당구 정자동'), '경기 성남시 분당구 정자동');
      expect(stripCarrierStatusNoiseTokens('서울 중구 을지로2가 SKT타워'), '서울 중구 을지로2가 SKT타워');
      expect(stripCarrierStatusNoiseTokens('경기 성남시 분당구 정자동 SKT 대리점'), '경기 성남시 분당구 정자동 SKT 대리점');
    });

    test('Kakao call card ignores SKT status-bar line at top', () {
      const rawText = '''
SKT 오전 1:20
SKT T전화
배정 완료
배정취소 메뉴
신원동
역전할머니맥주 고양신원점
경기 과천시 원문동
래미안슈르아파트 325동
100점
카드 | 확정
40,800 P
고객과 통화
''';
      final parsed = KakaoCallCardOcr.parseScreen(const [], rawText);
      expect(parsed.startLocation, '신원동 역전할머니맥주 고양신원점');
      expect(parsed.endLocation, '경기 과천시 원문동 래미안슈르아파트 325동');
      expect(parsed.startLocation, isNot(contains('SKT')));
      expect(parsed.grossFare, 40800);
    });

    test('Tmap completed trip detail ignores SKT status-bar between labels', () {
      const rawText = '''
01:55 SKT
운행번호
44520721
출발
SKT 오전 1:20
도착
서울 강서구 마곡동 902탭하우스 마곡발산점
실수익 36,000P
보험사
운행 상세 정보
경기 안산시 상록구 본오동 경기 안산시 상록구 본오동 963-9 SKT
보험종류 TMAP 대리 보험
DB손해보험
''';
      final parsed = TmapTripDetailOcr.tryParse(rawText);
      expect(parsed, isNotNull);
      expect(parsed!.startAddress, '서울 강서구 마곡동 902탭하우스 마곡발산점');
      expect(parsed.endAddress, '경기 안산시 상록구 본오동 경기 안산시 상록구 본오동 963-9');
      expect(parsed.startAddress, isNot(contains('SKT')));
      expect(parsed.endAddress, isNot(contains('SKT')));
      expect(parsed.grossFare, 36000);
    });

    test('GeocodingUtils builds spaced, deduped, road-branch and 대한민국 candidates', () {
      expect(GeocodingUtils.isValidSouthKoreaCoord(null, null), isFalse);
      expect(GeocodingUtils.isValidSouthKoreaCoord(0.0, 0.0), isFalse);
      expect(GeocodingUtils.isValidSouthKoreaCoord(37.5665, 126.9780), isTrue);
      expect(GeocodingUtils.isValidSouthKoreaCoord(40.7128, -74.0060), isFalse);

      final tmapDup = GeocodingUtils.buildGeocodeCandidates(
        '경기 안산시 상록구 본오동 경기 안산시 상록구 본오동 963-9',
      );
      expect(tmapDup.first, '경기 안산시 상록구 본오동 963-9');
      expect(tmapDup, contains('대한민국 경기 안산시 상록구 본오동 963-9'));

      final glued = GeocodingUtils.buildGeocodeCandidates('부천시원미구 중동1134-5');
      expect(glued, contains('부천시 원미구 중동 1134-5'));
      expect(glued, contains('부천시 원미구 중동'));

      final gluedPoi = GeocodingUtils.buildGeocodeCandidates('서울 마포구 합정동삼아빌딩');
      expect(gluedPoi, contains('서울 마포구 합정동'));

      final roadBranch = GeocodingUtils.buildGeocodeCandidates('경기 안양시 동안구 시민대로 327번길 11');
      expect(roadBranch, contains('경기 안양시 동안구 시민대로 327번길 11'));
      expect(roadBranch, contains('경기 안양시 동안구 시민대로 327번길'));

      // 도로명(영동대로/강동대로) 및 일반 상호(파리바게뜨)가 동/리 오절단되지 않아야 함
      final yeongdong = GeocodingUtils.buildGeocodeCandidates('서울 강남구 영동대로 513');
      expect(yeongdong, isNot(contains('서울 강남구 영동')));
      expect(yeongdong, contains('서울 강남구 영동대로 513'));
      final paris = GeocodingUtils.buildGeocodeCandidates('서울 강남구 파리바게뜨');
      expect(paris, isNot(contains('서울 강남구 파리')));
    });

    test('Floating app overlay icons and call-card banner/memo noise are stripped cleanly', () {
      // 샘플 1: 플로팅 앱 오버레이 텍스트
      expect(
        stripFloatingAppOverlayNoise(
          '경기 양주시 삼숭동 양주옥정역로제비앙메트로1단지 대리 LOGI TALK D2 기사용 기사님 kakao',
        ),
        '경기 양주시 삼숭동 양주옥정역로제비앙메트로1단지',
      );
      expect(isFloatingAppOverlayNoiseLine('대리 LOGI TALK D2 기사용 기사님 kakao'), isTrue);
      expect(stripFloatingAppOverlayNoise('경기 성남시 분당구 정자동 SKT 대리점'), '경기 성남시 분당구 정자동 SKT 대리점');

      // 샘플 2: 킥&휠금지 호출앱 기자
      expect(
        stripCommonCallCardBannerNoise('경기 수원시 영통구 킥&휠금지 호출앱 기자'),
        '경기 수원시 영통구',
      );

      // 샘플 3: 10분이내 근처기사만, 먼저!
      expect(
        stripCommonCallCardBannerNoise('서울 강남구 대치동 890-33 지 10분이내 근처기사만, 먼저!'),
        '서울 강남구 대치동 890-33 지',
      );

      // 샘플 4: 자동 설정된 주소입니다 안내 배너
      expect(
        stripCommonCallCardBannerNoise(
          '경기 김포시 구래동 자동 설정된 주소입니다 출발 전 고객과 정확한 목적지를 꼭 확인해 주세요. 세부 주소나 건물명이 필요할',
        ),
        '경기 김포시 구래동',
      );

      // 샘플 5: 예약 일시 + 실탑승자/전화번호/현금0원
      final s5 = stripCommonCallCardBannerNoise(
        '10 13(화 06:00 S후 서울 영등포구 여의도동 LG트윈타워 실탑승자:임동일010-9588-0994 김성현 현금 0원',
      );
      expect(s5, '서울 영등포구 여의도동 LG트윈타워');

      // 샘플 6: 1.세미 이상 필수! 킥보드,전동힐 절대금지!
      expect(
        stripCommonCallCardBannerNoise('남궁현 상무 1.세미 이상 필수! 킥보드,전동힐 절대금지! 2.대기'),
        '남궁현 상무',
      );

      // 샘플 7: 중간대기/출발대기/운행 중
      expect(
        stripCommonCallCardBannerNoise(
          '경기 하남시 하남선동 미사강변푸르지오2차 중간대기: 출발대기: 운행 중 (중간 대기 시작',
        ),
        '경기 하남시 하남선동 미사강변푸르지오2차',
      );

      // 샘플 8: 콜마너 상단 잔액 바 + 선두 콜론
      expect(
        stripCommonCallCardBannerNoise(': 한남동 아워홈그랜드하잇트용산점 잔액 : 134,664원'),
        '한남동 아워홈그랜드하잇트용산점',
      );
      expect(isCommonCallCardBannerNoiseLine('위치 : 한남동/ 아워홈그랜드하잇트용산점 잔액 : 134,664원'), isTrue);

      // 로지 실전 통합 검증: 출발지 끝 '지' + 10분이내 근처기사만, 도착지 플로팅 앱 오버레이
      const logiRaw = '''
요금 35000원
출발지
도착지
상세:서울 강남구 대치동 890-33 지 10분이내 근처기사만, 먼저!
경기 양주시 삼숭동 양주옥정역로제비앙메트로1단지 대리 LOGI TALK D2 기사용 기사님 kakao
완료
''';
      final logiParsed = LogiColmannerOcr.parseLogi(logiRaw);
      expect(logiParsed.startLocation, '서울 강남구 대치동 890-33');
      expect(logiParsed.endLocation, '경기 양주시 삼숭동 양주옥정역로제비앙메트로1단지');

      // 카카오 실전 통합 검증: 목적지 자동 설정 안내 배너 제거
      const kakaoRaw = '''
배정 완료
배정취소 메뉴
경기 고양시일산서구 주엽동
상록회관일산주엽점
경기 김포시 구래동
자동 설정된 주소입니다 출발 전 고객과 정확한 목적지를 꼭 확인해 주세요. 세부 주소나 건물명이 필요할
100점
카드 | 확정
28,000 P
''';
      final kakaoParsed = KakaoCallCardOcr.parseScreen(const [], kakaoRaw);
      expect(kakaoParsed.startLocation, '경기 고양시일산서구 주엽동 상록회관일산주엽점');
      expect(kakaoParsed.endLocation, '경기 김포시 구래동');
    });

    test('카카오 배정 완료 상단 상태바 10개 배지 노이즈로 인한 출발/도착 1칸 밀림 방지', () {
      const rawWithStatusCount = '''
SKT 2:56
10개
99
88
28
배정 완료
배정취소 메뉴
대리 기사용
기사님
상암동
투썸플레이스 디지털미디어시티역점
D1
서울 강북구 미아동
SK북한산시티아파트 134동
카드 | 확정
23,200 P
고객과 통화
고객과 메시지
고객과 만날 장소 길찾기
고객에게 위치정보가 공유됩니다.
밀어서 고객에게 도착알림
''';
      final parsed = KakaoCallCardOcr.parseScreen(const [], rawWithStatusCount);
      expect(parsed.startLocation, '상암동 투썸플레이스 디지털미디어시티역점');
      expect(parsed.endLocation, '서울 강북구 미아동 SK북한산시티아파트 134동');
      expect(parsed.grossFare, 23200);

      // 헤더('배정 완료') 위쪽에 임의의 한글 상태바 위젯이 들어온 경우도 헤더 절삭으로 방어
      const rawWithHangulStatusWidget = '''
SKT 2:56
미세좋음
배정 완료
배정취소 메뉴
상암동
투썸플레이스 디지털미디어시티역점
서울 강북구 미아동
SK북한산시티아파트 134동
카드 | 확정
23,200 P
''';
      final parsed2 = KakaoCallCardOcr.parseScreen(
        const [],
        rawWithHangulStatusWidget,
      );
      expect(parsed2.startLocation, '상암동 투썸플레이스 디지털미디어시티역점');
      expect(parsed2.endLocation, '서울 강북구 미아동 SK북한산시티아파트 134동');
      expect(parsed2.grossFare, 23200);
    });

    test('콜마너 차감합계(12,849원) 오인식 차단 및 도착지 축약 중복 토큰 제거 (2026-12-08 제보)', () {
      const rawText = '''
22:00 3 E T
위치: 화정동 28청춘창업소 잔액: 202,601원
고객전화
지사명 K드라이브(K드라이브)
고객명 *
출발지
도착지
출도
적요
차감합계
경기 고양시덕양구 화정동
상황실
킥보드x)고양덕양구청후문
연락처
경기 하남시 선동 미사강변푸르지오2차아파트
요금 55,000원 (예상 수의금:43,483원)
하남선동미사강변푸르지오2차@
현금 55000원
경로거리 : 46.7km
입금합계 합계 : 0원
고객위치
배차 취소
(예상소요시간 : 42분)
킥보드금지 /5업/전화먼저//킥보드불가 /킥보드xl
t친절히모셔주서요
고객정보 리보드불가 /리보드x친절히모셔주세요
합계: 12,849원
예상 운행수수료 : 1,000원
예상 고용보험료 : 239원
예상 산재보험료 : 278원
접수시간 오후09:5]
15718138
배차시간 오후09:5
출도경로
A
상황실
운행 시작
G.l 60
길안내
''';
      final parsed = LogiColmannerOcr.parseColmanner(rawText);
      expect(parsed.grossFare, 55000);
      expect(parsed.startLocation, '경기 고양시덕양구 화정동');
      expect(parsed.endLocation, '경기 하남시 선동 미사강변푸르지오2차아파트');

      // 실기기 Y좌표 정렬 시 하남선동미사강변푸르지오2차@ 줄이 요금 줄 위에 배치되는 경우도 중복 제거 검증
      final ySortedRaw = rawText.replaceFirst(
        '경기 하남시 선동 미사강변푸르지오2차아파트\n요금 55,000원 (예상 수의금:43,483원)\n하남선동미사강변푸르지오2차@',
        '경기 하남시 선동 미사강변푸르지오2차아파트\n하남선동미사강변푸르지오2차@\n요금 55,000원 (예상 수의금:43,483원)',
      );
      final parsedY = LogiColmannerOcr.parseColmanner(ySortedRaw);
      expect(parsedY.grossFare, 55000);
      expect(parsedY.startLocation, '경기 고양시덕양구 화정동');
      expect(parsedY.endLocation, '경기 하남시 선동 미사강변푸르지오2차아파트');
    });

    test('로지 fullText 통병합 유령요금(247,400원) 차단 및 오더번호 이후 차종(벤츠)·별표 제거 (2026-12-09 제보)', () {
      const rawText = '''
00:48 TT 0:
상세배차정보
운행 시작
발주사
이용개시번호
요금
입금액
고객
메모
적요
전화
전화2
출발지
도착지
고객ID
오더번호
차량번호
경로
안내
92413309857
40000
80009
일반 vvvip
[5A꽃>1588-친구 070-4512-4088 00:44]
고객과의 거리: 1009미터
16분 24초 남음
친절하고 안전하게 모셔주세요.
0508-5061-1602
미사아이에스비즈타워
상세:경기 하남시 덕풍동 미사이아이에스비즈타워
경기 부천시 중동)부천중동 위브더스테이트502동*
54468
1354114194
벤츠
출발지
지도
완료
처리
배차
취소
갱신
5O80
운행시작연기
서명
전화
전화
닫기
''';
      final parsed = LogiColmannerOcr.parseLogi(rawText);
      expect(parsed.grossFare, 40000);
      expect(parsed.startLocation, '경기 하남시 덕풍동 미사이아이에스비즈타워');
      expect(parsed.endLocation, isNot(contains('벤츠')));
      expect(parsed.endLocation.endsWith('*'), isFalse);
      expect(parsed.endLocation, contains('위브더스테이트502동'));

      // 실기기 Y좌표 정렬 재현: 거리(1009) + 남음(16분 24초) + 이용개시번호(기→7) + 40000 인접 시
      // 과거 '10091624740000' -> '247400' 유령 숫자로 40,000원을 덮어쓰던 현상 완벽 차단 확인
      const ySortedRaw = '''
00:48 TT 0:
상세배차정보
운행 시작
고객과의 거리: 1009미터
16분 24초 남음
발주사
이용개시번호
92413309857
요금
40000
입금액
80009
고객
일반 vvvip
메모
[5A꽃>1588-친구 070-4512-4088 00:44]
적요
친절하고 안전하게 모셔주세요.
전화
0508-5061-1602
전화2
출발지
미사아이에스비즈타워
상세:경기 하남시 덕풍동 미사이아이에스비즈타워
도착지
경기 부천시 중동)부천중동 위브더스테이트502동*
고객ID
54468
오더번호
1354114194
차량번호
벤츠
5O80
출발지
지도
완료
처리
배차
취소
갱신
운행시작연기
서명
닫기
''';
      final parsedY = LogiColmannerOcr.parseLogi(ySortedRaw);
      expect(parsedY.grossFare, 40000);
      expect(parsedY.startLocation, '경기 하남시 덕풍동 미사이아이에스비즈타워');
      expect(parsedY.endLocation, isNot(contains('벤츠')));
      expect(parsedY.endLocation.endsWith('*'), isFalse);

      // 기존 고액 분할 요금(155\n000 + 수수료 31,000) 복구 유지 확인
      const splitHighFareRaw = '''
상세완료정보
요금
입금액
155
000
31000
출발지
상세:세종 세종시 금남면 봉암리 151-0
도착지
경기 성남시 정자동
''';
      final parsedSplit = LogiColmannerOcr.parseLogi(splitHighFareRaw);
      expect(parsedSplit.grossFare, 155000);
    });

    test('카카오 프콜 3줄 출발지 밀림 방지 및 극동아파트 109동 보존·운영센터 노이즈 제외 (2026-12-08 제보)', () {
      const rawText = '''
SKT 8:39 1•
배정 완료
Tmoney
GO
TUrU
CAR
N
TALK
카드 |확정
신문로1가
신한투자증권 신한프리미어 패밀리오피스
||
광화문센터
서울 동작구 사당동
극동아파트 109동
고객 0 운영센터
배정취소 메뉴
.ls6
고객과 만날 장소 길찾기
31,200
고객에게 위치정보가 공유됩니다.
법인
밀어서 고객에게 도착알림
고객
(P)
대리
기사용
kalkao T
기사님
핸들포유
기사님
LOGI
DI
CALLMANEF
SOcar
elecle
대리 가계부
''';
      expect(KakaoCallCardOcr.detectKakaoProgram(rawText), KakaoCallCardOcr.programPro);
      final parsed = KakaoCallCardOcr.parseScreen(const [], rawText);
      expect(parsed.grossFare, 31200);
      expect(parsed.startLocation, '신문로1가 신한투자증권 신한프리미어 패밀리오피스 광화문센터');
      expect(parsed.endLocation, '서울 동작구 사당동 극동아파트 109동');
    });

    test('카카오 T전화 2종 잔여시간 만료 후 취소불가 표기 시 출발지 누락·도착지 병합 방지 (2026-12-17 제보)', () {
      List<TextBlock> makeBlocks(String raw) {
        final lines = raw
            .split('\n')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList();
        return [
          for (var i = 0; i < lines.length; i++)
            TextBlock(
              text: lines[i],
              lines: const [],
              boundingBox: Rect.fromLTWH(20, 40.0 + i * 90.0, 900, 60),
              recognizedLanguages: const [],
              cornerPoints: const [],
            ),
        ];
      }

      // 1) 🟢 기존 정상 케이스: 잔여 시간 54초 표기 (제보 스크린샷 원형)
      const normal54Sec = '''
SKT 10:56 LTE 41
T 전화 배정 완료
배정취소 메뉴
배정취소 가능 잔여 시간 : 54초
강남구 신사동 후꾸짱 ☆천사
성남시분당구 백현동 백현마을5단지아파트
법인 무료보험
카드 | 확정
44,000 P
고객 상황실 메모
고객과 만날 장소 길찾기
출발지에 도착하시면 도착완료 해주세요.
밀어서 고객에게 도착알림
''';
      expect(KakaoCallCardOcr.detectKakaoProgram(normal54Sec), KakaoCallCardOcr.programPro);
      final pNormal = KakaoCallCardOcr.parseScreen(makeBlocks(normal54Sec), normal54Sec);
      expect(pNormal.startLocation, '강남구 신사동 후꾸짱 ☆천사');
      expect(pNormal.endLocation, '성남시분당구 백현동 백현마을5단지아파트');
      expect(pNormal.grossFare, 44000);

      // 2) 🔴 제보 핵심 케이스: 대괄호 없는 단독 '취소불가' (위→아래 순서 + 실기기 ML Kit 컬럼 순서)
      const plainCancelUnavailable = '''
SKT 10:56 LTE 41
T 전화 배정 완료
취소불가
메뉴
강남구 신사동 후꾸짱 ☆천사
성남시분당구 백현동 백현마을5단지아파트
법인 무료보험
카드 | 확정
44,000 P
고객 상황실 메모
고객과 만날 장소 길찾기
출발지에 도착하시면 도착완료 해주세요.
밀어서 고객에게 도착알림
''';
      expect(KakaoCallCardOcr.detectKakaoProgram(plainCancelUnavailable), KakaoCallCardOcr.programPro);
      final pPlain = KakaoCallCardOcr.parseScreen(
        makeBlocks(plainCancelUnavailable),
        plainCancelUnavailable,
      );
      expect(pPlain.startLocation, '강남구 신사동 후꾸짱 ☆천사');
      expect(pPlain.endLocation, '성남시분당구 백현동 백현마을5단지아파트');
      expect(pPlain.grossFare, 44000);

      // 실기기 ML Kit 컬럼 정렬 순서 (카드|확정/고객 상단, 배정취소/취소불가 중앙·하단)
      const mlkitColumnOrder = '''
SKT 10:56 LTE 41
T 전화 배정 완료
카드 | 확정
고객
취소불가
강남구 신사동 후꾸짱 ☆천사
성남시분당구 백현동 백현마을5단지아파트
상황실
고객과 만날 장소 길찾기
취소불가
법인
무료보험
출발지에 도착하시면 도착완료 해주세요.
44,000 P
밀어서 고객에게 도착알림
메뉴
N 메모
''';
      final pMlkit = KakaoCallCardOcr.parseScreen(
        makeBlocks(mlkitColumnOrder),
        mlkitColumnOrder,
      );
      expect(pMlkit.startLocation, '강남구 신사동 후꾸짱 ☆천사');
      expect(pMlkit.endLocation, '성남시분당구 백현동 백현마을5단지아파트');
      expect(pMlkit.grossFare, 44000);

      // 3) 🔴 변형 케이스: '취소 불가'(공백), '배정 취소 불가', 2중 '취소불가', 공백 변형 잔여시간
      for (final banner in const [
        '취소 불가',
        '배정 취소 불가',
        '취소가 불가합니다',
        '취소불가\n취소불가',
        '배정 취소 가능 잔여 시간 : 54초',
        '잔여 시간 : 54초',
      ]) {
        final raw = '''
T 전화 배정 완료
$banner
강남구 신사동 후꾸짱 ☆천사
성남시분당구 백현동 백현마을5단지아파트
법인 무료보험
카드 | 확정
44,000 P
고객 상황실 메모
''';
        final p = KakaoCallCardOcr.parseScreen(makeBlocks(raw), raw);
        expect(p.startLocation, '강남구 신사동 후꾸짱 ☆천사', reason: 'banner=$banner');
        expect(p.endLocation, '성남시분당구 백현동 백현마을5단지아파트', reason: 'banner=$banner');
        expect(p.grossFare, 44000, reason: 'banner=$banner');
      }

      // 4) 🟢 주소와 같은 줄로 병합된 '[취소불가]' / '취소 불가' 토큰 제거 및 주소 보존
      for (final mergedStart in const [
        '[취소불가] 강남구 신사동 후꾸짱 ☆천사',
        '(취소 불가) 강남구 신사동 후꾸짱 ☆천사',
        '취소불가 강남구 신사동 후꾸짱 ☆천사',
      ]) {
        final raw = '''
T 전화 배정 완료
$mergedStart
성남시분당구 백현동 백현마을5단지아파트
법인 무료보험
카드 | 확정
44,000 P
고객 상황실 메모
''';
        final p = KakaoCallCardOcr.parseScreen(makeBlocks(raw), raw);
        expect(p.startLocation, '강남구 신사동 후꾸짱 ☆천사', reason: 'merged=$mergedStart');
        expect(p.endLocation, '성남시분당구 백현동 백현마을5단지아파트', reason: 'merged=$mergedStart');
      }
    });
  });
}

