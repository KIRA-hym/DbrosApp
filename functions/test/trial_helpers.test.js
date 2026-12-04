const test = require('node:test');
const assert = require('node:assert/strict');

const {
  FOURTEEN_DAYS_MS,
  KST_OFFSET_MS,
  normalizeEmail,
  computeEmailHash,
  normalizeClientDeviceHash,
  extractServerDeviceHash,
  makeTrialHistoryDocId,
  computeLaunchTrialExpiryMs,
  computeKstPromoExpiryMs,
} = require('../trial_helpers');

test('normalizeEmail: Gmail 점(.)·+별칭·googlemail·대소문자 정규화', () => {
  assert.equal(normalizeEmail('  Hong.Gil.Dong+test@Gmail.com '), 'honggildong@gmail.com');
  assert.equal(normalizeEmail('honggildong@googlemail.com'), 'honggildong@gmail.com');
  // 비-Gmail 도메인은 로컬파트 점(.) 유지
  assert.equal(normalizeEmail('Driver.Kim@naver.com'), 'driver.kim@naver.com');
  assert.equal(normalizeEmail(''), '');
});

test('computeEmailHash: Gmail 변형 이메일은 동일 해시 생성', () => {
  const h1 = computeEmailHash('dbros.driver@gmail.com');
  const h2 = computeEmailHash('DBROSDRIVER+promo@googlemail.com');
  const h3 = computeEmailHash('other.driver@gmail.com');
  assert.equal(h1, h2);
  assert.notEqual(h1, h3);
  assert.match(h1, /^[0-9a-f]{64}$/);
  assert.equal(computeEmailHash('invalid-email'), null);
});

test('normalizeClientDeviceHash / extractServerDeviceHash 검증', () => {
  const clientHash = 'a'.repeat(64);
  const serverHash = normalizeClientDeviceHash(clientHash.toUpperCase());
  assert.match(serverHash, /^[0-9a-f]{64}$/);
  assert.equal(extractServerDeviceHash(`device_${serverHash}`), serverHash);
  assert.equal(extractServerDeviceHash(clientHash), serverHash);

  assert.equal(normalizeClientDeviceHash(''), null);
  assert.equal(normalizeClientDeviceHash('too-short'), null);
  assert.equal(normalizeClientDeviceHash('../etc/passwd'), null);
});

test('makeTrialHistoryDocId: launch_trial과 프로모션 타입별 문서 ID 분리', () => {
  const emailHash = computeEmailHash('user@gmail.com');
  const devHash = normalizeClientDeviceHash('b'.repeat(64));

  assert.equal(makeTrialHistoryDocId('launch_trial', 'email', emailHash), `email_${emailHash}`);
  assert.equal(makeTrialHistoryDocId('launch_trial', 'device', devHash), `device_${devHash}`);

  const promoEmailDoc = makeTrialHistoryDocId('오픈이벤트', 'email', emailHash);
  const promoDevDoc = makeTrialHistoryDocId('오픈이벤트', 'device', devHash);
  assert.match(promoEmailDoc, /^promo_[0-9a-f]{16}__email_[0-9a-f]{64}$/);
  assert.match(promoDevDoc, /^promo_[0-9a-f]{16}__device_[0-9a-f]{64}$/);
  assert.notEqual(
    makeTrialHistoryDocId('오픈이벤트', 'email', emailHash),
    makeTrialHistoryDocId('추석이벤트', 'email', emailHash)
  );
});

test('computeLaunchTrialExpiryMs: 서버 시각 기준 +14일 및 기존 유효 기간 합산', () => {
  const serverNow = Date.UTC(2026, 11, 4, 4, 0, 0); // 2026-12-04 13:00 KST
  assert.equal(computeLaunchTrialExpiryMs(null, serverNow), serverNow + FOURTEEN_DAYS_MS);

  const expired = serverNow - 1000;
  assert.equal(computeLaunchTrialExpiryMs(expired, serverNow), serverNow + FOURTEEN_DAYS_MS);

  const active = serverNow + 5 * 24 * 60 * 60 * 1000;
  assert.equal(computeLaunchTrialExpiryMs(active, serverNow), active + FOURTEEN_DAYS_MS);
});

test('computeKstPromoExpiryMs: 한국 시간(KST) 자정 00:00:00 만료일 정합성', () => {
  // 2026-12-04 13:18:00 KST (= 2026-12-04 04:18:00 UTC)
  const serverNow = Date.UTC(2026, 11, 4, 4, 18, 0);
  const expMs = computeKstPromoExpiryMs(null, 1, serverNow);
  const kstExp = new Date(expMs + KST_OFFSET_MS);

  assert.equal(kstExp.getUTCFullYear(), 2027);
  assert.equal(kstExp.getUTCMonth(), 0); // 1월
  assert.equal(kstExp.getUTCDate(), 4);
  assert.equal(kstExp.getUTCHours(), 0);
  assert.equal(kstExp.getUTCMinutes(), 0);
  assert.equal(kstExp.getUTCSeconds(), 0);

  // 기존 14일 체험(2026-12-18 14:30 KST 만료) 중 1개월 쿠폰 적용 -> 2027-01-18 00:00:00 KST
  const activeTrialExp = Date.UTC(2026, 11, 18, 5, 30, 0); // 14:30 KST
  const stackedMs = computeKstPromoExpiryMs(activeTrialExp, 1, serverNow);
  const kstStacked = new Date(stackedMs + KST_OFFSET_MS);
  assert.equal(kstStacked.getUTCFullYear(), 2027);
  assert.equal(kstStacked.getUTCMonth(), 0);
  assert.equal(kstStacked.getUTCDate(), 18);
  assert.equal(kstStacked.getUTCHours(), 0);
  assert.equal(kstStacked.getUTCMinutes(), 0);
  assert.equal(kstStacked.getUTCSeconds(), 0);
});
