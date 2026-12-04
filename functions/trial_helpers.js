const crypto = require('crypto');

const FOURTEEN_DAYS_MS = 14 * 24 * 60 * 60 * 1000;
const KST_OFFSET_MS = 9 * 60 * 60 * 1000;

/**
 * 이메일 정규화:
 * - 소문자/트림
 * - googlemail.com -> gmail.com 통일
 * - Gmail 계열은 로컬파트의 점(.) 및 +별칭(+alias) 제거
 */
function normalizeEmail(email) {
  if (!email || typeof email !== 'string') return '';
  const trimmed = email.trim().toLowerCase();
  const atIndex = trimmed.indexOf('@');
  if (atIndex <= 0 || atIndex === trimmed.length - 1) return trimmed;

  let local = trimmed.slice(0, atIndex);
  let domain = trimmed.slice(atIndex + 1);

  if (domain === 'googlemail.com') {
    domain = 'gmail.com';
  }
  if (domain === 'gmail.com') {
    const plusIndex = local.indexOf('+');
    if (plusIndex >= 0) {
      local = local.slice(0, plusIndex);
    }
    local = local.replace(/\./g, '');
  }

  return `${local}@${domain}`;
}

function sha256Hex(value) {
  return crypto.createHash('sha256').update(String(value), 'utf8').digest('hex');
}

/**
 * 클라이언트에서 전달된 SHA-256 기기 해시(또는 16~128자 hex)를 검증하고
 * 서버 도메인 분리 해시로 변환합니다.
 */
function normalizeClientDeviceHash(rawDeviceHash) {
  if (!rawDeviceHash || typeof rawDeviceHash !== 'string') return null;
  const cleaned = rawDeviceHash.trim().toLowerCase();
  if (!/^[0-9a-f]{16,128}$/.test(cleaned)) return null;
  return sha256Hex(`dbros_device_v1:${cleaned}`);
}

/**
 * 이미 서버 형식으로 변환된 device_<64hex> 문서 ID이거나 클라이언트 해시일 때
 * 일관된 trial_history 기기 해시(64hex)를 추출합니다.
 */
function extractServerDeviceHash(value) {
  if (!value || typeof value !== 'string') return null;
  const cleaned = value.trim().toLowerCase();
  if (cleaned.startsWith('device_') && /^device_[0-9a-f]{64}$/.test(cleaned)) {
    return cleaned.slice('device_'.length);
  }
  return normalizeClientDeviceHash(cleaned);
}

function computeEmailHash(email) {
  const normalized = normalizeEmail(email);
  if (!normalized || !normalized.includes('@')) return null;
  return sha256Hex(`dbros_email_v1:${normalized}`);
}

/**
 * trial_history 컬렉션 문서 ID 생성.
 * - launch_trial: email_<hash>, device_<hash>
 * - 기타 프로모션 코드 타입: promo_<typeHash16>__email_<hash>, promo_<typeHash16>__device_<hash>
 */
function makeTrialHistoryDocId(promoType, scope, idHash) {
  if (!idHash || (scope !== 'email' && scope !== 'device')) return null;
  const type = String(promoType || 'launch_trial').trim() || 'launch_trial';
  if (type === 'launch_trial') {
    return `${scope}_${idHash}`;
  }
  const typeHash = sha256Hex(`promo_type_v1:${type}`).slice(0, 16);
  return `promo_${typeHash}__${scope}_${idHash}`;
}

/**
 * 14일 무료 체험 만료 시각 계산 (서버 시각 기준).
 * 기존 유효 프리미엄이 남아 있으면 거기에 +14일, 아니면 serverNowMs + 14일.
 */
function computeLaunchTrialExpiryMs(currentPremiumUntilMs, serverNowMs) {
  const baseMs =
    typeof currentPremiumUntilMs === 'number' && currentPremiumUntilMs > serverNowMs
      ? currentPremiumUntilMs
      : serverNowMs;
  return baseMs + FOURTEEN_DAYS_MS;
}

/**
 * 프로모션 코드 만료 시각 계산 (한국 시간 KST 자정 00:00:00 기준).
 * DbrosAdmin UserManagement.tsx의 isMidnightExpire(00:00:00 KST) 판별과 100% 호환.
 */
function computeKstPromoExpiryMs(currentPremiumUntilMs, durationMonths, serverNowMs) {
  const months =
    Number.isInteger(durationMonths) && durationMonths > 0 ? durationMonths : 1;
  const baseMs =
    typeof currentPremiumUntilMs === 'number' && currentPremiumUntilMs > serverNowMs
      ? currentPremiumUntilMs
      : serverNowMs;

  const kstWall = new Date(baseMs + KST_OFFSET_MS);
  const year = kstWall.getUTCFullYear();
  const month = kstWall.getUTCMonth();
  const day = kstWall.getUTCDate();

  return Date.UTC(year, month + months, day, 0, 0, 0, 0) - KST_OFFSET_MS;
}

module.exports = {
  FOURTEEN_DAYS_MS,
  KST_OFFSET_MS,
  normalizeEmail,
  sha256Hex,
  normalizeClientDeviceHash,
  extractServerDeviceHash,
  computeEmailHash,
  makeTrialHistoryDocId,
  computeLaunchTrialExpiryMs,
  computeKstPromoExpiryMs,
};
