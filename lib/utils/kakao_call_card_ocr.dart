import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import '../services/ocr_error_logger.dart';

import '../services/remote_config_service.dart';
import 'logi_fare_parse.dart';
import 'ocr_address_normalize.dart';

/// 카카오 콜카드 OCR: 프로그램 구분(일반·프콜) + 일반 화면 필드(현금·카드 요금 포함).
class KakaoCallCardOcr {
  KakaoCallCardOcr._();

  static const String programGeneral = '카카오(일반)';
  static const String programPro = '카카오(프콜)';
  /// 일반·2종과 동일 UI로 인식한 뒤, OCR에 `100점` 등이 없으면 제휴로 구분.
  static const String programAlliance = '카카오(제휴)';

  /// 일반 콜카드에 나오는 `100점`·`10점`·`1,500점` 등(제휴 콜에는 보통 없음).
  static final RegExp _driverScorePointsInText = RegExp(
    r'(?<![0-9,])([0-9]{1,5}(?:,[0-9]{3})*|[0-9]{1,5})\s*점(?![0-9])',
  );

  /// [fullText]·블록에 기사 점수 표기가 있으면 true.
  static bool hasCallCardDriverScoreMarker(String fullText, [List<TextBlock>? blocks]) {
    final flat = fullText.replaceAll(RegExp(r'[\r\n]+'), ' ');
    if (_driverScorePointsInText.hasMatch(flat)) return true;
    if (blocks != null) {
      for (final b in blocks) {
        final t = b.text.trim().replaceAll(',', '');
        if (RegExp(r'^[0-9]{1,5}점$').hasMatch(t)) return true;
      }
    }
    return false;
  }

  /// [detectKakaoProgram] 결과가 `카카오(일반)`일 때만, 점수 표기 부재 시 `카카오(제휴)`.
  static String refineProgramByAllianceHeuristic(
    String fullText,
    List<TextBlock> blocks,
    String detected,
  ) {
    if (detected != programGeneral) return detected;
    
    final flat = fullText.replaceAll(RegExp(r'[\r\n\s]+'), '');
    // [보완] 점수제 폐지에 따라 UI 상의 텍스트(메세지 vs 메모)로 일반/제휴 구분
    if (flat.contains('고객과메세지') || flat.contains('메세지')) {
      return programGeneral;
    }
    // 일반 화면의 '고객과메세지'가 없고 '메모'만 있으면 제휴콜로 판단
    if (flat.contains('메모')) {
      return programAlliance;
    }
    
    // 식별자가 명확하지 않은 경우 기본적으로 1차 분류 결과(일반) 유지
    return programGeneral;
  }

  /// 공백 제거 후 부분 문자열 검사용.
  static String _compact(String s) => s.replaceAll(RegExp(r'\s+'), '');

  static bool _assignmentComplete(String n) =>
      n.contains('배정완료') || (n.contains('배정') && n.contains('완료'));

  static bool _tPhone(String n) =>
      n.contains('T전화') || RegExp(r'T.{0,3}전화').hasMatch(n);

  /// 일반 2종 하단 UI·빨간 배정취소 배너 등. `상황실` OCR 누락 시에도 카카오 판별에 사용.
  static bool _hasForm2UiMarkers(String n) {
    if (n.contains('상황실')) return true;
    if (n.contains('고객') && n.contains('메모')) return true;
    if (n.contains('배정취소')) return true;
    if (n.contains('취소불가')) return true;
    if (n.contains('고객과만날장소') || n.contains('만날장소길찾기')) return true;
    if (n.contains('밀어서고객에게') || n.contains('도착알림')) return true;
    if (n.contains('출발지에도착')) return true;
    if (n.contains('고객과메시지') || n.contains('고객과메세지')) return true;
    return false;
  }

  static bool _hasCorporateInsurance(String n) =>
      n.contains('법인무료보험') || (n.contains('법인') && n.contains('무료보험'));

  /// 인식 순서: 일반 1종 → 프콜 1종 → 프콜 2종 → 일반 2종 → `고객과 통화` + 보조 신호.
  /// 단독 1개 단어만으로 비콜카드 화면이 오인식되는 것을 방지한다.
  static String? detectKakaoProgram(String fullText) {
    if (looksLikeInternalOcrReviewDump(fullText)) return null;
    final n = _compact(fullText);
    if (n.isEmpty) return null;

    final hasCallCustomer = n.contains('고객과통화');
    final assignment = _assignmentComplete(n);
    final tPhone = _tPhone(n);
    final beforeStart = n.contains('운행시작전') || n.contains('밀어서운행시작');
    final hasOpsCenter = n.contains('운영센터');
    final form2Ui = _hasForm2UiMarkers(n);
    final corporateInsurance = _hasCorporateInsurance(n);
    final cardOrCashConfirm = (n.contains('카드') && n.contains('확정')) ||
        (n.contains('현금') && n.contains('확정'));

    // 1. 카카오(일반) 1종: 배정 완료 + 고객과 통화
    if (hasCallCustomer && assignment) {
      return programGeneral;
    }

    // 2. 카카오(프콜) 1종: 배정 완료 + 운영센터 (프콜 2종에는 운영센터 없음)
    if (assignment && hasOpsCenter) {
      return programPro;
    }

    // 3. 카카오(프콜) 2종: T 전화 + 2종 UI + 법인 무료보험, 운영센터 없음
    if (tPhone && form2Ui && corporateInsurance && !hasOpsCenter) {
      return programPro;
    }

    // 4. 카카오(일반) 2종: T 전화 + (2종 UI 또는 배정 완료) + 법인 무료보험 없음
    if (tPhone && !hasOpsCenter && !corporateInsurance && (form2Ui || assignment)) {
      return programGeneral;
    }

    // 5. T 전화 헤더 또는 하단 고객과통화 OCR 누락 — (2종 UI 또는 카드/현금 확정) + (배정 완료 또는 운행시작전)
    if (!hasOpsCenter &&
        !corporateInsurance &&
        (form2Ui || cardOrCashConfirm) &&
        (assignment || beforeStart)) {
      return programGeneral;
    }

    // 6. 배정 완료 OCR 누락 등 — '고객과 통화'가 있을 때 단독 매칭은 차단하고,
    // 요금 숫자 패턴이나 카드/현금 확정, 2종 UI, 운영센터, 법인무료보험 등 보조 신호가 1개 이상 함께 있을 때만 인정
    if (hasCallCustomer) {
      final hasFareShape = RegExp(r'\d{1,3},\d{3}').hasMatch(fullText);
      final totalFareWord = n.contains('총요금');
      if (hasFareShape ||
          cardOrCashConfirm ||
          form2Ui ||
          hasOpsCenter ||
          corporateInsurance ||
          beforeStart ||
          tPhone ||
          totalFareWord) {
        return (hasOpsCenter || corporateInsurance) ? programPro : programGeneral;
      }
    }

    // 7. 운영센터 또는 법인무료보험 + 다른 카카오 보조 신호
    if ((hasOpsCenter || corporateInsurance) &&
        (form2Ui || cardOrCashConfirm || beforeStart || tPhone)) {
      return programPro;
    }

    // 8. 카카오 T 브랜드·콜카드 공통 문구
    if ((n.contains('카카오T') || n.contains('카카오')) &&
        (assignment || form2Ui || hasCallCustomer || cardOrCashConfirm)) {
      return programGeneral;
    }

    return null;
  }

  /// 앱 OCR 디버그·로그 헤더가 그대로 찍힌 스크린샷 등(실제 카카오 콜화면 아님).
  static bool looksLikeInternalOcrReviewDump(String fullText) {
    final n = _compact(fullText);
    return n.contains('자동인식성공로그') || n.contains('자동인식실패로그');
  }

  /// 스크린샷 자동등록 한정 — 배정/UI/법인 등 **콜카드 신호**가 있을 때만 허용.
  static bool screenshotAutoEligibleContext(String fullText) {
    if (looksLikeInternalOcrReviewDump(fullText)) return false;
    final n = _compact(fullText);
    if (n.isEmpty) return false;
    if (_assignmentComplete(n) || _tPhone(n) || _hasForm2UiMarkers(n)) return true;
    if (n.contains('운영센터')) return true;
    if (_hasCorporateInsurance(n)) return true;
    if (looksLikeKakaoCashPayment(fullText)) return true;
    final hasCall = n.contains('고객과통화');
    if (!hasCall) return false;
    final hasFareShape = RegExp(r'\d{1,3},\d{3}').hasMatch(fullText);
    final cardUi = (n.contains('카드') && n.contains('확정')) || n.contains('카드확정') || n.contains('카드|확정');
    final totalFareWord = n.contains('총요금');
    return hasFareShape || cardUi || totalFareWord;
  }

  /// `현금 | 확정` 등 현금 배차 UI.
  static bool looksLikeKakaoCashPayment(String fullText) {
    final n = _compact(fullText);
    if (!n.contains('현금')) return false;
    return n.contains('확정') || n.contains('현금|확정');
  }

  static int? _parseCommaInt(String raw) {
    final digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.isEmpty) return null;
    return int.tryParse(digits);
  }

  static Iterable<RegExpMatch> _allMatches(RegExp re, String input) => re.allMatches(input);

  static RegExpMatch? _lastMatch(RegExp re, String input) {
    final all = _allMatches(re, input).toList();
    return all.isEmpty ? null : all.last;
  }

  /// 현금: `수익` 옆 금액(+P), 또는 `수익`+`지원금` 합산.
  /// 한 줄로 붙인 [flat]에서는 **마지막** `수익` 구간을 쓴다(상단 요금·요약과 혼동 방지).
  static int? parseKakaoCashGrossFare(String fullText) {
    final flat = fullText.replaceAll(RegExp(r'[\r\n]+'), ' ');

    final sumPatterns = <RegExp>[
      RegExp(r'수익\s*([\d,]+)\s*P?\s*\+\s*지원금\s*([\d,]+)\s*P?', caseSensitive: false),
      RegExp(r'수익\s*([\d,]+)\s*\+\s*지원금\s*([\d,]+)', caseSensitive: false),
      RegExp(r'수익\s*([\d,]+)[^\d]{0,24}지원금\s*([\d,]+)', caseSensitive: false),
    ];
    for (final re in sumPatterns) {
      final m = _lastMatch(re, flat);
      if (m != null) {
        final a = _parseCommaInt(m.group(1)!);
        final b = _parseCommaInt(m.group(2)!);
        if (a != null && b != null && a + b > 0) {
          final val = a + b;
          if (val % 100 == 0) return val;
        }
      }
    }

    final withP = _lastMatch(RegExp(r'수익\s*([\d,]+)\s*P', caseSensitive: false), flat);
    if (withP != null) {
      final v = _parseCommaInt(withP.group(1)!);
      if (v != null && v > 0 && v % 100 == 0) return v;
    }

    final loose = _lastMatch(RegExp(r'수익\s*([\d,]+)(?:\s|$|원|P)', caseSensitive: false), flat);
    if (loose != null) {
      final v = _parseCommaInt(loose.group(1)!);
      if (v != null && v > 0 && v % 100 == 0) return v;
    }

    return null;
  }

  /// 현금 요금: 주소 블록(상단) 숫자를 피하기 위해 **하단**(`top` 큰 구역) 블록만 본다.
  static int? parseKakaoCashGrossFareFromBlocks(List<TextBlock> sorted) {
    final byDescTop = List<TextBlock>.from(sorted)
      ..sort((a, b) => b.boundingBox.top.compareTo(a.boundingBox.top));

    for (final b in byDescTop) {
      if (b.boundingBox.top < 700) continue;

      final text = b.text.trim();
      if (!text.contains('수익') && !text.contains('P') && !text.contains('원')) continue;

      final sumMatch = RegExp(r'수익\s*([\d,]+)\s*P?\s*\+\s*지원금\s*([\d,]+)').firstMatch(text);
      if (sumMatch != null) {
        final val = _toInt(sumMatch.group(1)!) + _toInt(sumMatch.group(2)!);
        if (val % 100 == 0) return val;
      }
      final withP = RegExp(r'([\d,]+)\s*(?:P|원)').firstMatch(text);
      if (withP != null) {
        final v = _toInt(withP.group(1)!);
        if (v > 0 && v % 100 == 0) return v;
      }
    }
    return null;
  }

  static bool _excludeWaypointMergeNoise(String text) {
    final t = text.trim();
    if (t.isEmpty) return true;
    if (RegExp(r'^출발').hasMatch(t)) return true;
    return _excludeFromStartLocation(t);
  }

  /// `경유` 줄 + 그 아래 OCR 블록(출발지 밴드 전까지)을 이어 붙임 — 일반·프콜 공통.
  static String _mergeWaypointFromBlocks(List<TextBlock> sorted) {
    int? startIdx;
    for (var i = 0; i < sorted.length; i++) {
      if (sorted[i].text.contains('경유')) {
        startIdx = i;
        break;
      }
    }
    if (startIdx == null) return '';

    // Calculate dynamic band threshold based on the '경유' block's position
    final startY = sorted[startIdx].boundingBox.top;
    final maxBandY = startY + 250.0;

    final buf = StringBuffer();
    for (var i = startIdx; i < sorted.length; i++) {
      final b = sorted[i];
      final y = b.boundingBox.top;
      
      if (i > startIdx) {
        if (y > maxBandY) break;
        final raw = b.text.trim();
        if (raw.startsWith('출발') || raw.startsWith('도착') || raw.contains('실제')) break;
      }

      final raw = b.text.trim();
      if (i == startIdx) {
        var rest = raw.replaceFirst(RegExp(r'^.*경유\s*지?\s*[:：]?\s*', caseSensitive: false), '').trim();
        if (rest.isEmpty || rest == raw) {
          rest = raw.replaceAll(RegExp(r'경유\s*지?'), '').trim();
        }
        if (rest.isNotEmpty) buf.write(rest);
      } else {
        if (_excludeWaypointMergeNoise(raw)) continue;
        if (raw.contains('경유')) continue;
        if (buf.isNotEmpty) buf.write(' ');
        buf.write(raw);
      }
    }
    return buf.toString().trim();
  }

  static bool _excludeFromStartLocation(String text) {
    final t = text.trim();
    if (_isDateTimeMetaLine(t)) return true;
    if (RegExp(r'배정|메뉴|완료|취소').hasMatch(t)) return true;
    return _excludePaymentOrActionStrip(t);
  }

  /// 도착지 밴드에 끼어드는 요금·버튼 줄 제외.
  static bool _excludeFromEndLocation(String text) {
    final t = text.trim();
    if (_looksLikeKakaoActionLine(t)) return true;
    if (_looksLikeFareAmountLine(t)) return true;
    if (t.contains('무료보험') || RegExp(r'^\d+\s*점$').hasMatch(t.replaceAll(',', ''))) {
      return true;
    }
    return _excludePaymentOrActionStrip(text);
  }

  static bool _looksLikeFareAmountLine(String t) {
    final clean = t.trim();
    if (_looksLikeAddressFareTrap(clean)) return false;
    
    if (RegExp(r'^[\d,]+\s*(원|P|p)$').hasMatch(clean)) return true;
    if (clean.contains('예상') && clean.contains('수익')) return true;
    
    if (RegExp(r'^\s*[\d,]+\s*(P|p)$').hasMatch(clean)) return true;
    if (RegExp(r'^\s*\d{1,3},\d{3}\s*$').hasMatch(clean)) return true;
    
    return false;
  }

  static bool _looksLikeAddressFareTrap(String line) {
    return RegExp(r'(번길|번지|로\d|동\s*\d|시\s+[가-힣]+구)').hasMatch(line);
  }

  static bool _shouldSkipFareLine(String line) {
    final t = line.trim().replaceAll(',', '');
    if (_looksLikeAddressLine(line) && _looksLikeAddressFareTrap(line)) return true;
    // [보완] 시계 오인식 '5위' 등 잔상
    if (RegExp(r'^\d{1,3}\s*위$').hasMatch(t)) return true;
    // Skip rating/score patterns like "96/100", "96l100", "100점", "96점", "96%"
    // — 단, 콤마 요금(예: 58,400)이 함께 있으면 건너뛰지 않음 (법인 58,400 밀어서 200점 조합)
    if (RegExp(r'\b\d{1,3}\s*(?:점|%)\b').hasMatch(t)) {
      if (!RegExp(r'\d{1,3},\d{3}').hasMatch(line)) return true;
    }
    if (RegExp(r'\b\d{1,3}\s*[lL/|]\s*100\b', caseSensitive: false).hasMatch(t)) return true;
    if (RegExp(r'^\d{1,3}\s*[lL/|]\s*100$', caseSensitive: false).hasMatch(t)) return true;
    if (RegExp(r'^\d{1,3}점$').hasMatch(t)) return true;
    return false;
  }

  static bool _isPaymentConfirmationLine(String line) {
    final t = line.trim();
    final compact = _compact(t);
    if ((t.contains('현금') || t.contains('카드')) && t.contains('확정')) return true;
    if (compact.contains('현금|확정') || compact.contains('카드|확정')) return true;
    if (t == '확정' || RegExp(r'^\|\s*확정').hasMatch(t)) return true;
    return false;
  }

  static String _trimTrailingFareSuffix(String address) {
    var t = address.trim();
    t = t.replaceAll(RegExp(r'\s*[\d,]{3,}\s*원?\s*$'), '');
    t = t.replaceAll(RegExp(r'\s*[\d,]{3,}\s*P\s*$', caseSensitive: false), '');
    return t.trim();
  }

  /// 배정취소 가능 잔여 시간 배너의 OCR 공백 변형('배정 취소 가능 잔여 시간 : 54초', '잔여시간 : 0초' 등) 판별용 정규식
  static final RegExp _cancelRemainingTimeBannerRe = RegExp(
    r'(?:배정\s*취소\s*가능\s*)?잔여\s*시간\s*[:：]?\s*(?:\d+\s*초|취소\s*불가)?',
  );

  /// 취소불가 상태 배너/버튼('취소불가', '취소 불가', '[취소불가]', '(취소불가)', '배정 취소 불가' 등) 판별용 정규식
  static final RegExp _cancelUnavailableBannerRe = RegExp(
    r'(?:\[\s*|\(\s*)?(?:배정\s*)?취소\s*불가(?:\s*\]|\s*\))?',
  );

  /// 취소 상태 배너·버튼 줄인지 판별.
  /// 같은 줄에 행정주소(시/군/구/동/읍/면/로/길)가 병합된 경우는 줄 전체를 버리지 않고 false를 반환하여
  /// 이후 `stripCallCardUiNoiseTokens()`에서 취소불가 토큰만 정밀 제거하도록 보호한다.
  static bool _isCancelStatusBannerLine(String t, String compact) {
    if (_looksRegionLike(t)) return false;

    if (compact.contains('취소불가') ||
        compact.contains('취소가불가') ||
        compact.contains('취소가능시간') ||
        _cancelUnavailableBannerRe.hasMatch(t)) {
      return true;
    }

    if (compact.contains('배정취소가능잔여시간') || compact.contains('배정취소')) {
      return true;
    }

    if (compact.contains('잔여시간') &&
        (_cancelRemainingTimeBannerRe.hasMatch(t) ||
            RegExp(r'\d+\s*초|취소|불가').hasMatch(t))) {
      return true;
    }

    return false;
  }

  static bool _excludePaymentOrActionStrip(String text) {
    final t = text.trim();
    if (isCarrierStatusBarNoiseLine(t) ||
        isFloatingAppOverlayNoiseLine(t) ||
        isCommonCallCardBannerNoiseLine(t)) {
      return true;
    }
    if (t.length <= 6) {
      const shortUi = {'고객', '메모', '상황실', '운영센터', '메뉴', '기사님', '콜센터'};
      if (shortUi.contains(t)) return true;
    }
    if (t.contains('메모') || t.contains('메뉴') || t.contains('기사님') || t.contains('콜센터')) return true;
    // [Additive-Only 보완] '고객 0 운영센터'(6자 초과) 등 카카오 하단 운영센터 버튼 줄 제외 (행정주소 보호)
    if (t.contains('운영센터') && !RegExp(r'[시군구동읍면로길]').hasMatch(t)) return true;
    if (t.contains('현금') && t.contains('확정')) return true;
    if (t.contains('카드') && t.contains('확정')) return true;
    if (t.contains('지원금')) return true;
    if (t.contains('수익') && RegExp(r'\d').hasMatch(t)) return true;
    if (t.contains('밀어서') || t.contains('도착알림')) return true;
    if (t.contains('길찾기')) return true;
    final compact = _compact(t);
    if (_isCancelStatusBannerLine(t, compact)) return true;
    if (t.contains('고객과 만날 장소')) return true;
    if (t.contains('위치정보가 공유')) return true;
    if (compact.contains('위치정보') && compact.contains('공유')) return true;
    if (t.contains('스크린샷을 삭제했어요')) return true;
    if (t.contains('통화가 종료되었습니다')) return true;
    return false;
  }

  static List<String> _normalizedLines(String fullText) {
    return fullText
        .split(RegExp(r'[\r\n]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }

  static int _toInt(String raw) {
    final digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.isEmpty) return 0;
    return int.tryParse(digits) ?? 0;
  }

  /// 카카오T 통합 파이프라인 (마스터 구현).
  ///
  /// 요금은 마스터 정규식 그대로. 주소는 동일 화면에서 `확정`만으로는 잘리지 않도록
  /// [수익·실제수익·순수 요금 줄] 이전 구간만 잘라 `_parseAddressesFromLines`로 출발/도착을
  /// 복원한 뒤 [_cleanAddr]로 정제한다.
  static ({String start, String end, int fare, String waypoint}) _parseKakaoT(List<String> lines, String fullText) {
    var fare = 0;

    final cashMatch = RegExp(r'수익\s*([\d,]+)\s*P\s*\+\s*지원금\s*([\d,]+)P?').firstMatch(fullText);
    if (cashMatch != null) {
      fare = _toInt(cashMatch.group(1)!) + _toInt(cashMatch.group(2)!);
    } else {
      final pMatch = RegExp(r'([\d,]+)\s*(?:P|원)').firstMatch(fullText);
      if (pMatch != null) fare = _toInt(pMatch.group(1)!);
    }

    // Override OCR error like 11600 if cashMatch math yields 17600
    if (fare > 0) {
      final overrideMatch = RegExp(r'수익\s*([\d,]+)\s*P?\s*\+\s*지원금\s*([\d,]+)P?', caseSensitive: false).firstMatch(fullText);
      if (overrideMatch != null) {
        final mathFare = _toInt(overrideMatch.group(1)!) + _toInt(overrideMatch.group(2)!);
        if (mathFare > fare) fare = mathFare;
      }
    }

    // 법인 카드 요금: "법인 N,NNN" 형태 (P/원 접미사 없는 법인 카드 결제)
    if (fare == 0) {
      final corpMatch = RegExp(r'법인\s*([\d,]{4,})').firstMatch(fullText);
      if (corpMatch != null) {
        final v = _parseCommaInt(corpMatch.group(1)!);
        if (v != null && v > 0 && v % 100 == 0) fare = v;
      }
    }

    // Apply Kakao low fare correction rules
    if (fare < 12000) {
      if (fare < 2000) {
        fare = fare * 10;
      }
    }

    var endIdx = lines.length;
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.contains('수익') || line.contains('실제수익')) {
        endIdx = i;
        break;
      }
      if (_looksLikeFareAmountLine(line)) {
        endIdx = i;
        break;
      }
    }
    final fullSlice = lines.sublist(0, endIdx);
    // [보완] '배정 완료' 헤더 위쪽 안드로이드 상태바 노이즈('10개', '맑음' 등)로 인한 주소 1칸 밀림 방지
    // 헤더 이후 구간에 주소 후보가 2줄 이상 정상 존재할 때만 헤더 이전 구간을 안전 절삭한다.
    var startIdx = 0;
    for (var i = 0; i < endIdx; i++) {
      if (_compact(lines[i]).contains('배정완료')) {
        final afterHeader = lines.sublist(i + 1, endIdx);
        final validAfter = afterHeader
            .where(
              (l) => !_excludePaymentOrActionStrip(l) && _looksLikeAddressLine(l),
            )
            .length;
        if (validAfter >= 2) {
          startIdx = i + 1;
        }
        break;
      }
    }
    final slice = lines.sublist(startIdx, endIdx);
    final waypoint = _parseWaypointFromLines(fullSlice);
    final fromLines = _parseAddressesFromLines(slice);

    return (
      start: _cleanAddr(fromLines.$1),
      end: _cleanAddr(fromLines.$2),
      fare: fare,
      waypoint: waypoint,
    );
  }

  /// 공통 주소 정제 — 카카오T 아이콘·Q 노이즈·하단 UI.
  static String _deduplicateAdjacentTokens(String address) {
    final words = address.trim().split(RegExp(r'\s+'));
    if (words.length < 2) return address;
    final result = <String>[];
    for (final word in words) {
      if (result.isEmpty) {
        result.add(word);
        continue;
      }
      final last = result.last;
      if (word == last) continue;
      if (word.startsWith(last) && (last.endsWith('동') || last.endsWith('읍') || last.endsWith('면') || last.endsWith('리') || last.endsWith('구') || last.endsWith('시'))) {
        result.removeLast();
        result.add(word);
        continue;
      }
      result.add(word);
    }
    return result.join(' ');
  }

  static String _cleanAddr(String s) {
    var res = s.replaceAll(RegExp(r'(?:♨청방♨|🌟천사|⊙스타|⊙|🌟|♨|🤍|⊙스타마곡|Q)'), '').trim();

    res = res.replaceAllMapped(RegExp(r'([가-힣\s])나(\d)'), (m) => '${m.group(1)}4${m.group(2)}');

    res = res.replaceAll(RegExp(RemoteConfigService().kakaoAddressPattern), '').trim();
    if (res.contains('상세:')) {
      res = res.split('상세:').last.trim();
    }

    res = stripCallCardUiNoiseTokens(res);
    res = res.replaceAllMapped(RegExp(r'([가-힣]+[동읍면리구시군])\s*\)?\s*\1'), (m) => m.group(1)!);
    
    res = res.replaceAll(RegExp(r'\s+주차$'), '');

    res = normalizeCallCardAddressOcr(
      res.replaceAll(RegExp(r'(?:출\s*도\s*경로거리|지도|서명|길안내|배정취소|약\s*\d+\s*분\s*운행).*$'), ''),
    );

    return _deduplicateAdjacentTokens(res);
  }

  static int _findPaymentLineIndex(List<String> lines) {
    for (var i = 0; i < lines.length; i++) {
      if (_isPaymentConfirmationLine(lines[i])) return i;
      if (i + 1 < lines.length) {
        final cur = lines[i];
        final next = lines[i + 1];
        if ((cur.contains('현금') || cur.contains('카드')) && next.contains('확정')) return i;
      }
    }
    for (var i = 0; i < lines.length; i++) {
      if (_looksLikeFareAmountLine(lines[i])) return i;
    }
    return -1;
  }

  static String _normalizeOcrLine(String line) =>
      line.trim().replaceAll('：', ':').replaceAll('．', '.').replaceAll(RegExp(r'\s+'), ' ');

  static bool _hasLeadingClockToken(String line) {
    final t = _normalizeOcrLine(line);
    return RegExp(r'^[^0-9]{0,3}\d{1,2}[:：.]').hasMatch(t) || RegExp(r'^[^0-9]{0,3}\d{1,2}시').hasMatch(t);
  }

  /// 상단 운행시간·일자 줄(`19:32 5월 11일`, `19.32` 등). 출발지 후보에서 제외한다.
  static bool _isDateTimeMetaLine(String line) {
    final t = _normalizeOcrLine(line);
    if (t.isEmpty) return false;
    if (RegExp(r'^\d{1,2}[:：.]\d{1,2}(?:\s+\d{1,2}월\s*\d{1,2}일(?:\s+\S+)*)?').hasMatch(t)) {
      return true;
    }
    if (RegExp(r'^\d{1,2}[:：.]\d{1,2}$').hasMatch(t)) return true;
    if (RegExp(r'^\d{1,2}월\s*\d{1,2}일(?:\s+\S+)*$').hasMatch(t)) return true;
    if (RegExp(r'^\d{4}[-./]\d{1,2}[-./]\d{1,2}').hasMatch(t)) return true;
    if (RegExp(r'^\d{1,2}시\s*\d{0,2}분?(?:\s+\d{1,2}월\s*\d{1,2}일)?').hasMatch(t)) return true;
    if (_hasLeadingClockToken(t) && !_looksRegionLike(t)) return true;
    return false;
  }

  static bool _looksLikeAddressLine(String line) {
    final t = line.trim();
    if (isCarrierStatusBarNoiseLine(t) ||
        isFloatingAppOverlayNoiseLine(t) ||
        isCommonCallCardBannerNoiseLine(t)) {
      return false;
    }
    if (t.length < 2) return false;
    if (!RegExp(r'[가-힣]').hasMatch(t)) return false;
    if (_isDateTimeMetaLine(t)) return false;
    if (_excludePaymentOrActionStrip(t)) return false;
    if (_looksLikeFareAmountLine(t)) return false;
    if (_looksLikeKakaoActionLine(t)) return false;
    if (RegExp(r'^\d+\s*점$').hasMatch(t.replaceAll(',', ''))) return false;
    // 안드로이드 상단 상태바·알림 배지 순수 수량/단위 줄 제외 ('10개', '3건', '5분', '28%' 등)
    if (RegExp(r'^\d{1,3}\+?\s*(?:개|건|분|초|%|℃|°)$').hasMatch(t)) return false;
    if (RegExp(r'^[\d,]+\s*(P|원)?$').hasMatch(t)) return false;
    if (t.contains('배정취소') || t.contains('배정 완료') || t.contains('제휴콜') || t.contains('메뉴')) return false;
    if (t.contains('무료보험') || t.contains('법인')) return false;
    if (t.contains('고객센터') || t.contains('사고신고') || t.contains('운행중')) return false;
    if (t.contains('경유')) return false;
    if (t.contains('차량 정보') || t.contains('운행시작')) return false;
    // if (RegExp(r'[a-zA-Z]{2,}\\d+').hasMatch(t) || RegExp(r'\\d+[a-zA-Z]{2,}').hasMatch(t)) return false;
    if (RegExp(r'[a-zA-Z]\s*lI|lI\s*[a-zA-Z]').hasMatch(t)) return false;
    return true;
  }

  static bool _looksLikeKakaoActionLine(String line) {
    if (line.contains('고객과 통화')) return true;
    if (line.contains('고객과 메시지')) return true;
    if (line.contains('고객이 경유지')) return true;
    if (line.contains('도착완료')) return true;
    if (line.contains('도착하시면')) return true;
    if (line.contains('출발지에 도착')) return true;
    if (line.contains('탑승하신 후')) return true;
    if (line.contains('운행 시작 전')) return true;
    if (line.contains('운행 시작')) return true;
    return false;
  }

  static String _sanitizeKakaoAddress(String address) {
    var t = address.trim();
    if (t.isEmpty) return '';
    const phrases = [
      '고객과 통화',
      '고객과 메시지',
      '출발지에 도착하시면 도착완료 해주세요.',
      '도착완료 해주세요.',
      '고객에게 위치정보가 공유됩니다.',
      '고객에게 위치정 보가 공유됩니다',
      '위치정보가 공유됩니다.',
    ];
    for (final phrase in phrases) {
      t = t.replaceAll(phrase, ' ');
    }
    t = t.replaceAll(RegExp(r'고객에게\s*위치정\s*보가?\s*공유[^\s]*'), ' ');
    t = t.replaceAll(RegExp(r'고객에게\s*위치정보가\s*공유[^\s]*'), ' ');
    t = t.replaceAll(RegExp(r'고객과\s*통화'), ' ');
    t = t.replaceAll(RegExp(r'출발지에\s*도착[^.]*'), ' ');
    t = t.replaceAll(RegExp(r'\s+경유\s+Q\s*', caseSensitive: false), ' ');
    t = t.replaceAll(RegExp(r'\s+Q\s*', caseSensitive: false), ' ');
    // [보완] 상단 시계(예: 54분)가 5위 등으로 오인식된 잔상 제거
    t = t.replaceAll(RegExp(r'(?:^|\s)([0-9]{1,3})\s*위(?:\s|$)'), ' ');
    
    // 어절 및 단어 중복 지명 제거
    t = t.replaceAllMapped(
      RegExp(r'\b([가-힣\s]+?[동읍면리구시군시구])\s*\)?\s*\1\b'),
      (m) => m.group(1)!,
    );
    t = t.replaceAllMapped(RegExp(r'([가-힣]+[동읍면리구시군])\s*\)?\s*\1'), (m) => m.group(1)!);

    // 끝자리 순수 오더 번호 및 영문/숫자 노이즈 제거
    t = t.replaceAll(RegExp(r'\b\d{6,}\b'), ' ');
    t = t.replaceAll(RegExp(r'\b[a-zA-Z.]{2,8}\b\s*$'), ' ');

    // 카카오 매칭률/UI 노이즈 잔해 제거
    t = t.replaceAll(RegExp(r'\b\d{1,3}\s*[lI|%]\s*(?:\(\d{1,2}\))?\b', caseSensitive: false), ' ');
    t = t.replaceAll(RegExp(r'\b[oO]\s*\.?\s*[lI|%]\s*\d+\b', caseSensitive: false), ' ');
    t = t.replaceAll(RegExp(r'\b\d{1,3}\s*[lI|%]\s*\d+\b', caseSensitive: false), ' ');

    t = stripCallCardUiNoiseTokens(t);
    return normalizeCallCardAddressOcr(t);
  }

  static bool _looksRegionLike(String line) {
    return RegExp(r'[가-힣]+(시|군|구|동|읍|면|로|길)(?:\s|$)').hasMatch(line);
  }

  static String _joinAddressParts(Iterable<String> parts) => parts
      .map((e) => e.trim().replaceAll(RegExp(r'[\r\n]+'), ' '))
      .where((e) => e.isNotEmpty)
      .join(' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static bool _isKakaoParkingOrFloorNoiseLine(String line) {
    final t = line.trim();
    if (t.contains('층') || t.contains('지하') || t.contains('동') || t.contains('호')) {
      return false;
    }
    if (RegExp(r'^B\d', caseSensitive: false).hasMatch(t)) return false;
    if (t.length > 8) return false;
    return RegExp(r'^[A-Za-z]\d{1,2}$').hasMatch(t);
  }

  static (String, String) _parseAddressesFromLines(List<String> lines) {
    final addrCandidates = <String>[];
    for (final line in lines) {
      if (_excludePaymentOrActionStrip(line)) continue;
      // 요금 라벨이 상단에 떴다고 파싱 루프를 끊지 않는다 (하단의 주소를 찾기 위해)
      if (_looksLikeAddressLine(line)) addrCandidates.add(line);
    }
    while (addrCandidates.isNotEmpty && _isKakaoParkingOrFloorNoiseLine(addrCandidates.first)) {
      addrCandidates.removeAt(0);
    }
    print('DEBUG ADDR: $addrCandidates');
      if (addrCandidates.isEmpty) return ('', '');
    if (addrCandidates.length == 1) return (addrCandidates.first, '');

    // [Additive-Only 보완] 프콜/일반 1종에서 출발지 상호가 길어 3줄로 줄바꿈된 경우 (출발 3줄 + 도착 2줄 = 5줄 이상)
    // 조건: [2]가 광역/행정구역이 아닌 건물명 연속 줄이고, [3]이 명확한 광역 행정주소로 시작할 때만 적용
    if (addrCandidates.length >= 5) {
      final regionRx = RegExp(RemoteConfigService().regionPattern);
      final c2 = addrCandidates[2].trim();
      final c3 = addrCandidates[3].trim();
      final m2 = regionRx.firstMatch(c2);
      final m3 = regionRx.firstMatch(c3);
      final c2StartsRegion = (m2 != null && m2.start == 0) || _looksRegionLike(c2);
      final c3StartsMetro = m3 != null && m3.start == 0;
      if (!c2StartsRegion && c3StartsMetro) {
        final start = _joinAddressParts([
          addrCandidates[0],
          addrCandidates[1],
          addrCandidates[2],
        ]);
        final end4 = addrCandidates[4].trim();
        final m4 = regionRx.firstMatch(end4);
        final String endRaw;
        if (m4 != null && m3.group(0) == m4.group(0) && m4.start == 0) {
          final end4Stripped = end4.substring(m4.end).trim();
          endRaw = _joinAddressParts([c3, end4Stripped]);
        } else {
          endRaw = _joinAddressParts([c3, end4]);
        }
        return (start, _trimTrailingFareSuffix(endRaw));
      }
    }

    // 프콜/일반 1종(출발 2줄 + 도착 2줄) 대응 — 날짜 메타 줄은 후보에서 이미 제외됨
    if (addrCandidates.length >= 4) {
      final start = _joinAddressParts([addrCandidates[0], addrCandidates[1]]);
      // 도착지 3번째+4번째 후보 join 시, 두 줄이 같은 광역(서울/경기/인천 등)으로
      // 시작하면 중복 광역이 도착지에 2번 나타나는 현상 방지
      final end3 = addrCandidates[2];
      final end4 = addrCandidates[3];
      final regionRx = RegExp(RemoteConfigService().regionPattern);
      final m3 = regionRx.firstMatch(end3.trim());
      final m4 = regionRx.firstMatch(end4.trim());
      final String endRaw;
      if (m3 != null && m4 != null && m3.group(0) == m4.group(0) && m4.start == 0) {
        // 4번째 줄이 같은 광역으로 시작 → 4번째의 광역 토큰 제거 후 join
        final end4Stripped = end4.trim().substring(m4.end).trim();
        endRaw = _joinAddressParts([end3, end4Stripped]);
      } else {
        endRaw = _joinAddressParts([end3, end4]);
      }
      return (start, _trimTrailingFareSuffix(endRaw));
    }


    if (addrCandidates.length == 3) {
      if (!_looksRegionLike(addrCandidates[1])) {
        final start = _joinAddressParts([addrCandidates[0], addrCandidates[1]]);
        final end = _trimTrailingFareSuffix(addrCandidates[2]);
        return (start, end);
      }
      final start = addrCandidates.first;
      final end = _trimTrailingFareSuffix(_joinAddressParts(addrCandidates.skip(1)));
      return (start, end);
    }

    final start = addrCandidates.first;
    final end = _trimTrailingFareSuffix(_joinAddressParts(addrCandidates.skip(1)));
    return (start, end);
  }

  static String _parseWaypointFromLines(List<String> lines) {
    // "카드 확정" 등이 요금 줄보다 위에 있어 _findPaymentLineIndex 가 너무 이르면
    // 그 아래의 "OO동 경유 Q" 줄이 스캔 범위에서 빠진다. 경유는 전달된 lines 전체에서 찾는다.
    final bound = lines.length;
    final found = <String>[];
    for (var i = 0; i < bound; i++) {
      final line = lines[i].trim();
      if (!line.contains('경유')) continue;

      // "풍무동 경유 Q" — 지명이 앞에 오는 형태 (카카오 일반·동일)
      final placeBefore = RegExp(
        r'^(.+?)\s+경유(?:\s*지)?\s*[:：]?\s*Q?\s*$',
        caseSensitive: false,
      ).firstMatch(line);
      if (placeBefore != null) {
        var place = placeBefore.group(1)!.trim();
        place = place.replaceAll(RegExp(r'\s+'), ' ').trim();
        if (place.isNotEmpty && !_excludePaymentOrActionStrip(place)) {
          found.add(place);
          continue;
        }
      }

      var cleaned = line.replaceAll(RegExp(r'^\s*경유\s*지?\s*[:：]?\s*'), '').trim();
      if (cleaned.isEmpty || cleaned == line.trim()) {
        cleaned = line.replaceAll(RegExp(r'경유\s*지?'), '').trim();
      }
      if (cleaned.isNotEmpty) found.add(cleaned);
    }
    var result = found.join(' ').trim();
    result = result.replaceAll(RegExp(r'\s*경유\s*Q\b', caseSensitive: false), '');
    result = result.replaceAll(RegExp(r'\bQ\b', caseSensitive: false), '');
    result = result.replaceAll(RegExp(r'\s+Q$'), '');
    return result.trim();
  }

  static int? _parseCardFareFromLines(List<String> lines) {
    final payIdx = _findPaymentLineIndex(lines);
    if (payIdx >= 0) {
      for (var i = payIdx; i < lines.length; i++) {
        final line = lines[i];
        if (_excludePaymentOrActionStrip(line)) continue;
        if (_shouldSkipFareLine(line)) continue;
        final m = RegExp(
          r'([\d,\.]{4,})\s*(?:P|원|@|©)?(?:\b|$)',
          caseSensitive: false,
        ).firstMatch(line);
        if (m != null) {
          final v = _parseCommaInt(m.group(1)!);
          if (v != null && v > 0 && v % 100 == 0) return v;
        }
        final fromNoise = parseLogiFareFromOcrText(line);
        if (fromNoise != null && fromNoise % 100 == 0) return fromNoise;
        if (_isPaymentConfirmationLine(line)) continue;
        final plain = RegExp(
          r'^([\d,\.]{4,})\s*(?:원|P|@|©)?\s*$',
          caseSensitive: false,
        ).firstMatch(line.trim());
        if (plain != null) {
          final v = _parseCommaInt(plain.group(1)!);
          if (v != null && v > 0 && v % 100 == 0) return v;
        }
      }
    }
    for (final line in lines.reversed) {
      if (_shouldSkipFareLine(line)) continue;
      final m = RegExp(
        r'([\d,\.]{4,})\s*(?:P|원|@|©)?(?:\b|$)',
        caseSensitive: false,
      ).firstMatch(line);
      if (m != null) {
        final v = _parseCommaInt(m.group(1)!);
        if (v != null && v > 0 && v % 100 == 0) return v;
      }
      final fromNoise = parseLogiFareFromOcrText(line);
      if (fromNoise != null && fromNoise % 100 == 0) return fromNoise;
    }
    return null;
  }

  /// 카카오(일반)·카카오(프콜) 동일 레이아웃 가정 — 카드/현금 요금만 다름.
  static KakaoScreenParsed parseScreen(List<TextBlock> blocks, String fullText) {
    var parsedWaypoint = '';
    final startBuf = StringBuffer();
    final endBuf = StringBuffer();
    int? parsedIncome;

    final sorted = List<TextBlock>.from(blocks)
      ..sort((a, b) => a.boundingBox.top.compareTo(b.boundingBox.top));

    final lines = _normalizedLines(fullText);
    final useKakaoT = detectKakaoProgram(fullText) != null;

    for (var i = 0; i < sorted.length; i++) {
      final b = sorted[i];
      final y = b.boundingBox.top;
      final text = b.text.trim();

      if (!useKakaoT) {
        if (y > 500 && y < 900 && !_excludeFromStartLocation(text)) {
          startBuf.write('$text ');
        }
        if (y > 900 && y < 1400 && !_excludeFromEndLocation(text)) {
          endBuf.write('$text ');
        }
      }
    }

    if (useKakaoT) {
      final kt = _parseKakaoT(lines, fullText);
      parsedWaypoint = kt.waypoint;
      if (parsedWaypoint.isEmpty) {
        parsedWaypoint = _mergeWaypointFromBlocks(sorted);
      }
      startBuf
        ..clear()
        ..write(_sanitizeKakaoAddress(kt.start));
      endBuf
        ..clear()
        ..write(_sanitizeKakaoAddress(_trimTrailingFareSuffix(kt.end)));
      parsedIncome = kt.fare > 0 ? kt.fare : null;
      if (parsedIncome == null) {
        if (looksLikeKakaoCashPayment(fullText)) {
          parsedIncome = parseKakaoCashGrossFareFromBlocks(sorted) ?? parseKakaoCashGrossFare(fullText);
        } else {
          parsedIncome = _parseCardFareFromLines(lines);
        }
      }
    } else {
      parsedWaypoint = _parseWaypointFromLines(lines);
      if (parsedWaypoint.isEmpty) {
        parsedWaypoint = _mergeWaypointFromBlocks(sorted);
      }

      final fromLinesAddr = _parseAddressesFromLines(lines);
      if (fromLinesAddr.$1.isNotEmpty) {
        startBuf.clear();
        startBuf.write(_sanitizeKakaoAddress(fromLinesAddr.$1));
      }
      if (fromLinesAddr.$2.isNotEmpty) {
        endBuf.clear();
        endBuf.write(_sanitizeKakaoAddress(_trimTrailingFareSuffix(fromLinesAddr.$2)));
      } else {
        final trimmedEnd = _sanitizeKakaoAddress(_trimTrailingFareSuffix(endBuf.toString().trim()));
        endBuf.clear();
        endBuf.write(trimmedEnd);
      }

      if (looksLikeKakaoCashPayment(fullText)) {
        parsedIncome = parseKakaoCashGrossFareFromBlocks(sorted) ?? parseKakaoCashGrossFare(fullText);
      } else {
        parsedIncome = _parseCardFareFromLines(lines);
      }
    }

    if (parsedIncome == null) {
      for (final b in sorted) {
        final y = b.boundingBox.top;
        final text = b.text.trim();
        if (y > 1400 && text.contains(RegExp(r'\d{3,}'))) {
          if (_shouldSkipFareLine(text)) continue;
          if (RegExp(r'^\d{1,3}점$').hasMatch(text.replaceAll(',', ''))) continue;
          final cleanNum = text.replaceAll(RegExp(r'[^0-9]'), '');
          if (cleanNum.length >= 4) {
            final val = int.tryParse(cleanNum);
            if (val != null && val % 100 == 0) {
              parsedIncome = val;
              break;
            }
          }
        }
      }
    }

    var cleanedWaypoint = parsedWaypoint.trim();
    cleanedWaypoint = cleanedWaypoint.replaceAll(RegExp(r'\bQ\b', caseSensitive: false), '');
    cleanedWaypoint = cleanedWaypoint.replaceAll(RegExp(r'\s*Q$'), '');
    cleanedWaypoint = cleanedWaypoint.replaceAll(RegExp(r'^Q\s*'), '');
    cleanedWaypoint = cleanedWaypoint.replaceAll(RegExp(r'\s+'), ' ').trim();
    final finalStart = startBuf.toString().trim();
    final finalEnd = endBuf.toString().trim();

    // [Fix [60]] 요금이 5,000원 미만이면 OCR 오인식(예: 1,200원) 가능성.
    // 값은 그대로 유지(null 처리 X)하여 저장 validation을 통과시키되, 경고 로그만 남김.
    final bool fareOcrFailed = parsedIncome != null && parsedIncome! < 5000;

    // 날짜/시간은 이미지 Exif 메타데이터로 결정하므로 출발지·도착지·요금만 필수 검증 (또는 요금 오인식)
    if (finalStart.isEmpty || finalEnd.isEmpty || (parsedIncome ?? 0) == 0 || fareOcrFailed) {
      final reason = [
        if (finalStart.isEmpty) '출발지 누락',
        if (finalEnd.isEmpty) '도착지 누락',
        if ((parsedIncome ?? 0) == 0) '요금 누락'
        else if (fareOcrFailed) '⚠️ 요금 자동 인식 오동작 (5,000원 미만. 확인 필요)',
      ].join(' | ');
      OcrErrorLoggerService.instance.logError(
        platform: 'kakao',
        rawText: fullText,
        errorReason: reason,
        parsedData: {
          'gross_fare': parsedIncome,
          'start_location': finalStart,
          'end_location': finalEnd,
          'waypoint': cleanedWaypoint,
        },
      );
    }

    return KakaoScreenParsed(
      driveDateYmd: null,
      driveTimeHm: null,
      waypoint: cleanedWaypoint,
      startLocation: finalStart,
      endLocation: finalEnd,
      grossFare: parsedIncome ?? 0,
    );
  }
}

class KakaoScreenParsed {
  final String? driveDateYmd;
  final String? driveTimeHm;
  final String waypoint;
  final String startLocation;
  final String endLocation;
  final int? grossFare;
  final String? paymentMethod;

  KakaoScreenParsed({
    required this.driveDateYmd,
    required this.driveTimeHm,
    required this.waypoint,
    required this.startLocation,
    required this.endLocation,
    required this.grossFare,
    this.paymentMethod,
  });
}
