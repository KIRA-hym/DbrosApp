const { onDocumentCreated } = require('firebase-functions/v2/firestore');
const { onSchedule } = require('firebase-functions/v2/scheduler');
const { onRequest } = require('firebase-functions/v2/https');
const admin = require('firebase-admin');

if (!admin.apps.length) admin.initializeApp();
const db = admin.firestore();
const BATCH_SIZE = 500;

async function doGenerate() {
  console.log('Start generating call points JSON for App Sync...');

  const [snapshot, corrSnapshot] = await Promise.all([
    db.collection('shared_call_points').orderBy('timestamp', 'desc').limit(20000).get(),
    db.collection('callPointCorrections').get()
  ]);

  const correctionsMap = new Map();
  corrSnapshot.forEach(doc => {
    correctionsMap.set(doc.id, doc.data());
  });

  const points = [];
  const stats = { kakao: 0, logi: 0, colmaner: 0, tmap: 0, handle: 0, total: 0 };

  // 중복 제거: (start_lat 소수점4자리, start_lng 소수점4자리, program) 동일하면
  // timestamp desc 기준 가장 최근 1건만 유지
  const seen = new Set();
  snapshot.forEach(doc => {
    const data = doc.data();
    if (data.start_lat && data.start_lng) {
      const program = data.program || 'other';
      const created_at = data.timestamp ? data.timestamp.toDate().toISOString() : new Date().toISOString();
      const rawKey = `${created_at}_${program}`;
      const corrKey = rawKey.replace(/[^a-zA-Z0-9_\-가-힣]/g, '_');
      
      const corr = correctionsMap.get(corrKey);
      
      let lat = data.start_lat;
      let lng = data.start_lng;
      let sl = data.start_location || '출발지 정보 없음';
      let el = data.end_location || '도착지 정보 없음';

      // 👑 여기서 수정한 좌표/주소를 원본 JSON에 덮어씌움 (앱 연동 시 완벽해짐)
      if (corr) {
        if (corr.lat != null) lat = corr.lat;
        if (corr.lng != null) lng = corr.lng;
        if (corr.sl) sl = corr.sl;
        if (corr.el) el = corr.el;
      }
      
      const latR = parseFloat(lat).toFixed(4);
      const lngR = parseFloat(lng).toFixed(4);
      const dedupKey = `${latR}_${lngR}_${program}`;
      if (seen.has(dedupKey)) return; // 중복 스킵
      seen.add(dedupKey);

      points.push({
        start_lat: lat,
        start_lng: lng,
        type: 'shared',
        program: program,
        start_location: sl,
        end_location: el,
        gross_fare: data.gross_fare || 0,
        drive_time: data.drive_time || '', // 추가된 운행시간
        created_at: created_at
      });

      if (program.includes('카카오')) stats.kakao++;
      else if (program.includes('로지')) stats.logi++;
      else if (program.includes('콜마너')) stats.colmaner++;
      else if (program.includes('티맵')) stats.tmap++;
      else if (program.includes('핸들')) stats.handle++;
      stats.total++;
    }
  });

  const bucket = admin.storage().bucket();

  const dataFile = bucket.file('shared_coordinates.json');
  await dataFile.save(JSON.stringify(points), {
    metadata: { contentType: 'application/json', cacheControl: 'public, max-age=3600' }
  });

  const version = new Date().getTime();
  const metaFile = bucket.file('shared_coordinates_metadata.json');
  await metaFile.save(JSON.stringify({ version: version }), {
    metadata: { contentType: 'application/json', cacheControl: 'public, max-age=60' }
  });

  const adminPayload = {
    updatedAtISO: new Date().toISOString(),
    stats: stats,
    points: points.map(p => ({
      lat: p.start_lat,
      lng: p.start_lng,
      type: 'shared',
      program: p.program,
      t: p.program, // 하위호환 유지
      sl: p.start_location,
      el: p.end_location,
      f: p.gross_fare,
      dt: p.drive_time, // 추가: 앱에서 인식한 운행시간(문자열)
      time: p.created_at
    }))
  };
  const adminFile = bucket.file('public/call_points_map.json');
  await adminFile.save(JSON.stringify(adminPayload), {
    metadata: { contentType: 'application/json', cacheControl: 'public, max-age=3600' }
  });

  console.log(`Successfully generated JSON files. total=${stats.total} (deduped from ${snapshot.size})`);
  return adminPayload;
}

exports.testGenerate = onRequest({ cors: true }, async (req, res) => {
  try {
    const payload = await doGenerate();
    res.json(payload);
  } catch (err) {
    res.status(500).send(err.toString());
  }
});

exports.sendAdminPush = onDocumentCreated('admin_push_requests/{docId}', async (event) => {
  const snapshot = event.data;
  if (!snapshot) {
    console.log("No data associated with the event");
    return;
  }
  const data = snapshot.data();
  if (data.status !== 'pending') return;

  const title = data.title;
  const body = data.body;

  try {
    let tokens = [];
    if (data.targetUids && Array.isArray(data.targetUids) && data.targetUids.length > 0) {
      const promises = data.targetUids.map(uid => db.collection('fcm_tokens').doc(uid).get());
      const docs = await Promise.all(promises);
      docs.forEach(doc => {
        if (doc.exists && doc.data().token) {
          tokens.push(doc.data().token);
        }
      });
    } else {
      const tokensSnapshot = await db.collection('fcm_tokens').get();
      tokensSnapshot.forEach(doc => {
        const tokenData = doc.data();
        if (tokenData.token) {
          tokens.push(tokenData.token);
        }
      });
    }

    if (tokens.length === 0) {
      console.log("No FCM tokens found.");
      await snapshot.ref.update({ status: 'completed', result: 'no_tokens' });
      return;
    }

    const message = {
      notification: { title: title, body: body },
      tokens: tokens
    };

    const response = await admin.messaging().sendEachForMulticast(message);
    console.log(response.successCount + " messages were sent successfully");

    await snapshot.ref.update({
      status: 'completed',
      successCount: response.successCount,
      failureCount: response.failureCount
    });
  } catch (error) {
    console.error("Error sending push notification:", error);
    await snapshot.ref.update({
      status: 'error',
      error: error.toString()
    });
  }
});

exports.generateCallPointsJson = onSchedule(
  { schedule: '0 6 * * *', timeZone: 'Asia/Seoul', timeoutSeconds: 300, memory: '512MiB' },
  async (event) => { await doGenerate(); }
);

exports.getCallPointsMap = onRequest({ cors: true }, async (req, res) => {
  try {
    const bucket = admin.storage().bucket();
    const file = bucket.file('public/call_points_map.json');
    const [exists] = await file.exists();
    if (!exists) {
      res.status(404).send('Not Found');
      return;
    }
    const [data] = await file.download();
    res.set('Cache-Control', 'public, max-age=3600');
    res.json(JSON.parse(data.toString('utf8')));
  } catch (err) {
    res.status(500).send(err.toString());
  }
});

exports.revenuecatWebhook = onRequest({ cors: true }, async (req, res) => {
  try {
    const event = req.body.event;
    if (!event) {
      res.status(400).send('No event');
      return;
    }

    const uid = event.app_user_id;
    const type = event.type;

    if (!uid) {
      res.status(400).send('No app_user_id');
      return;
    }

    const activeEvents = ['INITIAL_PURCHASE', 'RENEWAL', 'UNCANCELLATION', 'NON_RENEWING_PURCHASE', 'PRODUCT_CHANGE'];
    const nowMs = Date.now();

    const updateData = {
      rcLastEventType: type,
      rcLastEventTime: admin.firestore.FieldValue.serverTimestamp()
    };

    if (event.product_id) {
      updateData.rcProductId = event.product_id;
    }
    if (event.expiration_at_ms) {
      updateData.rcExpiresAt = admin.firestore.Timestamp.fromMillis(event.expiration_at_ms);
    }

    if (activeEvents.includes(type)) {
      updateData.isRevenueCatPremium = true;
      updateData.rcWillRenew = true;
    } else if (type === 'CANCELLATION') {
      // 환불(CUSTOMER_SUPPORT)이거나 이미 만료시간이 지난 경우에만 즉시 비활성화,
      // 일반 해지 예약(기간 남음)인 경우 만료일(EXPIRATION)까지 유료 구독 상태 유지
      const isRefundOrExpired =
        event.cancellation_reason === 'CUSTOMER_SUPPORT' ||
        (event.expiration_at_ms && event.expiration_at_ms <= nowMs);
      updateData.isRevenueCatPremium = !isRefundOrExpired;
      updateData.rcWillRenew = false;
    } else if (type === 'BILLING_ISSUE') {
      const stillInGrace =
        (event.grace_period_expiration_at_ms && event.grace_period_expiration_at_ms > nowMs) ||
        (event.expiration_at_ms && event.expiration_at_ms > nowMs);
      updateData.isRevenueCatPremium = !!stillInGrace;
      updateData.rcWillRenew = false;
    } else if (type === 'EXPIRATION' || type === 'REFUND') {
      updateData.isRevenueCatPremium = false;
      updateData.rcWillRenew = false;
    }

    await db.collection('users').doc(uid).set(updateData, { merge: true });

    console.log('Updated ' + uid + ' premium status via RevenueCat Webhook (' + type + ')');
    res.status(200).send('OK');
  } catch (err) {
    console.error('RevenueCat Webhook Error:', err);
    res.status(500).send(err.toString());
  }
});

const { onCall, HttpsError } = require('firebase-functions/v2/https');
const admob = require('./admob');
exports.fetchAdmobStats = admob.fetchAdmobStats;

const {
  computeEmailHash,
  normalizeClientDeviceHash,
  extractServerDeviceHash,
  makeTrialHistoryDocId,
  computeLaunchTrialExpiryMs,
  computeKstPromoExpiryMs,
} = require('./trial_helpers');

const TRIAL_HISTORY_COLLECTION = 'trial_history';

class ApiError extends Error {
  constructor(status, code, message) {
    super(message);
    this.status = status;
    this.code = code;
  }
}

async function verifyBearerAuth(req) {
  const authHeader = req.headers.authorization || req.headers.Authorization || '';
  if (typeof authHeader !== 'string' || !authHeader.startsWith('Bearer ')) {
    throw new ApiError(401, 'UNAUTHENTICATED', '로그인이 필요합니다.');
  }
  const idToken = authHeader.slice('Bearer '.length).trim();
  if (!idToken) {
    throw new ApiError(401, 'UNAUTHENTICATED', '유효한 인증 토큰이 없습니다.');
  }
  try {
    const decoded = await admin.auth().verifyIdToken(idToken);
    return {
      uid: decoded.uid,
      email: decoded.email || '',
    };
  } catch (err) {
    console.error('verifyIdToken failed:', err);
    throw new ApiError(401, 'INVALID_TOKEN', '로그인 인증이 만료되었습니다. 다시 로그인해주세요.');
  }
}

function sendApiError(res, err, fallbackLogTag) {
  if (err instanceof ApiError) {
    res.status(err.status).json({
      ok: false,
      code: err.code,
      message: err.message,
    });
    return;
  }
  console.error(`[${fallbackLogTag}] Unexpected error:`, err);
  res.status(500).json({
    ok: false,
    code: 'INTERNAL',
    message: '서버 처리 중 오류가 발생했습니다. 잠시 후 다시 시도해주세요.',
  });
}

function getTimestampMillis(value) {
  if (!value) return null;
  if (typeof value.toMillis === 'function') return value.toMillis();
  if (value instanceof Date) return value.getTime();
  return null;
}

/**
 * 로그인/동기화 시 14일 무료 체험 자격 조회 + 기존 체험 완료 유저 자동 백필
 */
exports.checkTrialEligibility = onRequest({ cors: true }, async (req, res) => {
  if (req.method !== 'POST') {
    res.status(405).json({ ok: false, code: 'METHOD_NOT_ALLOWED', message: 'POST 요청만 지원합니다.' });
    return;
  }

  try {
    const auth = await verifyBearerAuth(req);
    const body = req.body && typeof req.body === 'object' ? req.body : {};
    const deviceHash = normalizeClientDeviceHash(body.deviceHash);

    const userRef = db.collection('users').doc(auth.uid);
    const userSnap = await userRef.get();
    const userData = userSnap.exists ? (userSnap.data() || {}) : {};
    const effectiveEmail = auth.email || userData.email || '';
    const emailHash = computeEmailHash(effectiveEmail);

    const emailDocId = makeTrialHistoryDocId('launch_trial', 'email', emailHash);
    const deviceDocId = makeTrialHistoryDocId('launch_trial', 'device', deviceHash);

    const emailRef = emailDocId ? db.collection(TRIAL_HISTORY_COLLECTION).doc(emailDocId) : null;
    const deviceRef = deviceDocId ? db.collection(TRIAL_HISTORY_COLLECTION).doc(deviceDocId) : null;

    const [emailSnap, deviceSnap] = await Promise.all([
      emailRef ? emailRef.get() : Promise.resolve(null),
      deviceRef ? deviceRef.get() : Promise.resolve(null),
    ]);

    const usedPromotionTypes = Array.isArray(userData.usedPromotionTypes)
      ? userData.usedPromotionTypes.map(String)
      : [];
    const uidUsed = usedPromotionTypes.includes('launch_trial');
    const emailUsed = Boolean(emailSnap && emailSnap.exists);
    const deviceUsed = Boolean(deviceSnap && deviceSnap.exists);

    // 기존(업데이트 전) 이미 14일 무료 체험 또는 프로모션을 사용한 유저의 이메일/기기 해시를 trial_history로 자동 백필
    const hasNonTrialPromo = usedPromotionTypes.some((t) => t !== 'launch_trial');
    const needsLaunchBackfill =
      uidUsed && ((emailRef && !emailUsed) || (deviceRef && !deviceUsed));
    const needsPromoDeviceBackfill =
      hasNonTrialPromo &&
      Boolean(deviceHash) &&
      userData.lastPromoDeviceHash !== `device_${deviceHash}`;

    if (needsLaunchBackfill || needsPromoDeviceBackfill) {
      const batch = db.batch();
      const nowServerTs = admin.firestore.FieldValue.serverTimestamp();
      for (const promoType of usedPromotionTypes) {
        const pEmailDocId = makeTrialHistoryDocId(promoType, 'email', emailHash);
        const pDeviceDocId = makeTrialHistoryDocId(promoType, 'device', deviceHash);
        const kind = promoType === 'launch_trial' ? 'launch_trial' : 'promo_code';
        if (pEmailDocId) {
          batch.set(
            db.collection(TRIAL_HISTORY_COLLECTION).doc(pEmailDocId),
            {
              kind,
              scope: 'email',
              promoType,
              uid: auth.uid,
              emailHash,
              ...(deviceHash ? { deviceHash } : {}),
              source: 'auto_backfill',
              updatedAt: nowServerTs,
            },
            { merge: true }
          );
        }
        if (pDeviceDocId) {
          batch.set(
            db.collection(TRIAL_HISTORY_COLLECTION).doc(pDeviceDocId),
            {
              kind,
              scope: 'device',
              promoType,
              uid: auth.uid,
              ...(emailHash ? { emailHash } : {}),
              deviceHash,
              source: 'auto_backfill',
              updatedAt: nowServerTs,
            },
            { merge: true }
          );
        }
      }
      if (deviceHash && userSnap.exists) {
        const deviceUpdate = {};
        if (uidUsed) deviceUpdate.lastTrialDeviceHash = `device_${deviceHash}`;
        if (hasNonTrialPromo) deviceUpdate.lastPromoDeviceHash = `device_${deviceHash}`;
        if (Object.keys(deviceUpdate).length > 0) {
          batch.set(userRef, deviceUpdate, { merge: true });
        }
      }
      await batch.commit();
    }

    const alreadyUsed = uidUsed || emailUsed || deviceUsed;
    const reason = uidUsed ? 'uid' : emailUsed ? 'email' : deviceUsed ? 'device' : null;

    res.status(200).json({
      ok: true,
      eligible: !alreadyUsed,
      alreadyUsed,
      reason,
      serverNowMs: Date.now(),
    });
  } catch (err) {
    sendApiError(res, err, 'checkTrialEligibility');
  }
});

/**
 * 14일 무료 체험 시작 (서버 시각 + UID/이메일 해시/기기 해시 3중 원자적 중복 차단)
 */
exports.startLaunchTrial = onRequest({ cors: true }, async (req, res) => {
  if (req.method !== 'POST') {
    res.status(405).json({ ok: false, code: 'METHOD_NOT_ALLOWED', message: 'POST 요청만 지원합니다.' });
    return;
  }

  try {
    const auth = await verifyBearerAuth(req);
    const body = req.body && typeof req.body === 'object' ? req.body : {};
    const platform = String(body.platform || '').toLowerCase();
    const deviceHash = normalizeClientDeviceHash(body.deviceHash);

    if (platform === 'android' && !deviceHash) {
      throw new ApiError(
        400,
        'DEVICE_ID_REQUIRED',
        '기기 식별 정보를 확인할 수 없습니다. 앱을 재시작한 뒤 다시 시도해주세요.'
      );
    }

    const userRef = db.collection('users').doc(auth.uid);
    const tokenEmailHash = computeEmailHash(auth.email);
    const deviceDocId = makeTrialHistoryDocId('launch_trial', 'device', deviceHash);
    const deviceRef = deviceDocId ? db.collection(TRIAL_HISTORY_COLLECTION).doc(deviceDocId) : null;

    let grantedUntilMs = 0;
    let serverNowMs = Date.now();

    await db.runTransaction(async (tx) => {
      const userSnap = await tx.get(userRef);
      const userData = userSnap.exists ? (userSnap.data() || {}) : {};
      const effectiveEmail = auth.email || userData.email || '';
      const emailHash = tokenEmailHash || computeEmailHash(effectiveEmail);
      const emailDocId = makeTrialHistoryDocId('launch_trial', 'email', emailHash);
      const emailRef = emailDocId ? db.collection(TRIAL_HISTORY_COLLECTION).doc(emailDocId) : null;

      const [emailSnap, deviceSnap] = await Promise.all([
        emailRef ? tx.get(emailRef) : Promise.resolve(null),
        deviceRef ? tx.get(deviceRef) : Promise.resolve(null),
      ]);

      const usedPromotionTypes = Array.isArray(userData.usedPromotionTypes)
        ? userData.usedPromotionTypes.map(String)
        : [];

      if (usedPromotionTypes.includes('launch_trial')) {
        throw new ApiError(409, 'ALREADY_USED', '이미 무료 체험을 사용하셨습니다.');
      }
      if (emailSnap && emailSnap.exists) {
        throw new ApiError(409, 'ALREADY_USED_EMAIL', '이미 무료 체험을 사용하신 계정(이메일)입니다.');
      }
      if (deviceSnap && deviceSnap.exists) {
        throw new ApiError(409, 'ALREADY_USED_DEVICE', '이미 이 기기에서 14일 무료 체험을 사용하셨습니다.');
      }

      serverNowMs = Date.now();
      const currentPremiumUntilMs = getTimestampMillis(userData.premiumUntil);
      const newPremiumUntilMs = computeLaunchTrialExpiryMs(currentPremiumUntilMs, serverNowMs);
      grantedUntilMs = newPremiumUntilMs;

      const nowServerTs = admin.firestore.FieldValue.serverTimestamp();
      const userUpdate = {
        uid: auth.uid,
        ...(effectiveEmail ? { email: effectiveEmail } : {}),
        promoStartedAt: nowServerTs,
        premiumUntil: admin.firestore.Timestamp.fromMillis(newPremiumUntilMs),
        usedPromotionTypes: admin.firestore.FieldValue.arrayUnion('launch_trial'),
        ...(deviceHash ? { lastTrialDeviceHash: `device_${deviceHash}` } : {}),
      };
      if (!userSnap.exists) {
        userUpdate.createdAt = nowServerTs;
        userUpdate.isBanned = false;
        userUpdate.isAdmin = false;
      }
      tx.set(userRef, userUpdate, { merge: true });

      if (emailRef) {
        tx.set(emailRef, {
          kind: 'launch_trial',
          scope: 'email',
          promoType: 'launch_trial',
          uid: auth.uid,
          emailHash,
          ...(deviceHash ? { deviceHash } : {}),
          usedAt: nowServerTs,
        });
      }
      if (deviceRef) {
        tx.set(deviceRef, {
          kind: 'launch_trial',
          scope: 'device',
          promoType: 'launch_trial',
          uid: auth.uid,
          ...(emailHash ? { emailHash } : {}),
          deviceHash,
          usedAt: nowServerTs,
        });
      }
    });

    res.status(200).json({
      ok: true,
      premiumUntilMs: grantedUntilMs,
      serverNowMs,
    });
  } catch (err) {
    sendApiError(res, err, 'startLaunchTrial');
  }
});

/**
 * 프로모션 쿠폰 적용 (서버 KST 자정 기준 + 타입별 이메일/기기 해시 3중 중복 차단)
 */
exports.applyPromotionCode = onRequest({ cors: true }, async (req, res) => {
  if (req.method !== 'POST') {
    res.status(405).json({ ok: false, code: 'METHOD_NOT_ALLOWED', message: 'POST 요청만 지원합니다.' });
    return;
  }

  try {
    const auth = await verifyBearerAuth(req);
    const body = req.body && typeof req.body === 'object' ? req.body : {};
    const code = typeof body.code === 'string' ? body.code.trim() : '';
    const platform = String(body.platform || '').toLowerCase();
    const deviceHash = normalizeClientDeviceHash(body.deviceHash);

    if (!code) {
      throw new ApiError(400, 'INVALID_CODE', '프로모션 코드를 입력해주세요.');
    }
    if (platform === 'android' && !deviceHash) {
      throw new ApiError(
        400,
        'DEVICE_ID_REQUIRED',
        '기기 식별 정보를 확인할 수 없습니다. 앱을 재시작한 뒤 다시 시도해주세요.'
      );
    }

    const codeRef = db.collection('promotion_codes').doc(code);
    const userRef = db.collection('users').doc(auth.uid);
    const tokenEmailHash = computeEmailHash(auth.email);

    let grantedUntilMs = 0;
    let appliedType = '미지정';
    let serverNowMs = Date.now();

    await db.runTransaction(async (tx) => {
      const [codeSnap, userSnap] = await Promise.all([tx.get(codeRef), tx.get(userRef)]);

      if (!codeSnap.exists) {
        throw new ApiError(404, 'CODE_NOT_FOUND', '존재하지 않는 코드입니다.');
      }

      const codeData = codeSnap.data() || {};
      const isMultiUse = codeData.isMultiUse === true;
      if (codeData.isUsed === true && !isMultiUse) {
        throw new ApiError(409, 'CODE_ALREADY_USED', '이미 사용된 코드입니다.');
      }

      const promoType = String(codeData.type || '미지정');
      appliedType = promoType;
      const durationMonths = Number(codeData.durationMonths) > 0
        ? Math.floor(Number(codeData.durationMonths))
        : 1;

      const userData = userSnap.exists ? (userSnap.data() || {}) : {};
      const effectiveEmail = auth.email || userData.email || '';
      const emailHash = tokenEmailHash || computeEmailHash(effectiveEmail);

      const promoEmailDocId = makeTrialHistoryDocId(promoType, 'email', emailHash);
      const promoDeviceDocId = makeTrialHistoryDocId(promoType, 'device', deviceHash);
      const promoEmailRef = promoEmailDocId
        ? db.collection(TRIAL_HISTORY_COLLECTION).doc(promoEmailDocId)
        : null;
      const promoDeviceRef = promoDeviceDocId
        ? db.collection(TRIAL_HISTORY_COLLECTION).doc(promoDeviceDocId)
        : null;

      const [promoEmailSnap, promoDeviceSnap] = await Promise.all([
        promoEmailRef ? tx.get(promoEmailRef) : Promise.resolve(null),
        promoDeviceRef ? tx.get(promoDeviceRef) : Promise.resolve(null),
      ]);

      const usedPromotionTypes = Array.isArray(userData.usedPromotionTypes)
        ? userData.usedPromotionTypes.map(String)
        : [];

      if (
        usedPromotionTypes.includes(promoType) ||
        (promoEmailSnap && promoEmailSnap.exists) ||
        (promoDeviceSnap && promoDeviceSnap.exists)
      ) {
        throw new ApiError(409, 'PROMO_ALREADY_USED', '이미 참여하신 프로모션(이벤트)입니다.');
      }

      serverNowMs = Date.now();
      const currentPremiumUntilMs = getTimestampMillis(userData.premiumUntil);
      const newPremiumUntilMs = computeKstPromoExpiryMs(
        currentPremiumUntilMs,
        durationMonths,
        serverNowMs
      );
      grantedUntilMs = newPremiumUntilMs;

      const nowServerTs = admin.firestore.FieldValue.serverTimestamp();
      if (!isMultiUse) {
        tx.update(codeRef, {
          isUsed: true,
          usedBy: auth.uid,
          usedAt: nowServerTs,
        });
      } else {
        tx.update(codeRef, {
          usedAt: nowServerTs,
        });
      }

      const userUpdate = {
        uid: auth.uid,
        ...(effectiveEmail ? { email: effectiveEmail } : {}),
        promoStartedAt: nowServerTs,
        premiumUntil: admin.firestore.Timestamp.fromMillis(newPremiumUntilMs),
        usedPromotionTypes: admin.firestore.FieldValue.arrayUnion(promoType),
        ...(deviceHash ? { lastPromoDeviceHash: `device_${deviceHash}` } : {}),
      };
      if (!userSnap.exists) {
        userUpdate.createdAt = nowServerTs;
        userUpdate.isBanned = false;
        userUpdate.isAdmin = false;
      }
      tx.set(userRef, userUpdate, { merge: true });

      const kind = promoType === 'launch_trial' ? 'launch_trial' : 'promo_code';
      if (promoEmailRef) {
        tx.set(promoEmailRef, {
          kind,
          scope: 'email',
          promoType,
          code,
          uid: auth.uid,
          emailHash,
          ...(deviceHash ? { deviceHash } : {}),
          usedAt: nowServerTs,
        });
      }
      if (promoDeviceRef) {
        tx.set(promoDeviceRef, {
          kind,
          scope: 'device',
          promoType,
          code,
          uid: auth.uid,
          ...(emailHash ? { emailHash } : {}),
          deviceHash,
          usedAt: nowServerTs,
        });
      }
    });

    res.status(200).json({
      ok: true,
      premiumUntilMs: grantedUntilMs,
      promoType: appliedType,
      serverNowMs,
    });
  } catch (err) {
    sendApiError(res, err, 'applyPromotionCode');
  }
});

/**
 * 회원 탈퇴 (체험/프로모션 영구 이력 보존 후 Firestore + Firebase Auth 일괄 안전 삭제)
 */
exports.deleteUserAccount = onRequest({ cors: true }, async (req, res) => {
  if (req.method !== 'POST') {
    res.status(405).json({ ok: false, code: 'METHOD_NOT_ALLOWED', message: 'POST 요청만 지원합니다.' });
    return;
  }

  try {
    const auth = await verifyBearerAuth(req);
    const body = req.body && typeof req.body === 'object' ? req.body : {};
    const incomingDeviceHash = normalizeClientDeviceHash(body.deviceHash);

    const userRef = db.collection('users').doc(auth.uid);
    const fcmRef = db.collection('fcm_tokens').doc(auth.uid);
    const userSnap = await userRef.get();
    const userData = userSnap.exists ? (userSnap.data() || {}) : {};

    const effectiveEmail = auth.email || userData.email || '';
    const emailHash = computeEmailHash(effectiveEmail);
    const usedPromotionTypes = Array.isArray(userData.usedPromotionTypes)
      ? userData.usedPromotionTypes.map(String)
      : [];

    const deviceHashSet = new Set();
    if (incomingDeviceHash) deviceHashSet.add(incomingDeviceHash);
    const storedTrialDev = extractServerDeviceHash(userData.lastTrialDeviceHash);
    if (storedTrialDev) deviceHashSet.add(storedTrialDev);
    const storedPromoDev = extractServerDeviceHash(userData.lastPromoDeviceHash);
    if (storedPromoDev) deviceHashSet.add(storedPromoDev);

    // 1. 탈퇴 전 무료체험/프로모션 영구 이력 보존
    const batch = db.batch();
    const nowServerTs = admin.firestore.FieldValue.serverTimestamp();
    for (const promoType of usedPromotionTypes) {
      const kind = promoType === 'launch_trial' ? 'launch_trial' : 'promo_code';
      const emailDocId = makeTrialHistoryDocId(promoType, 'email', emailHash);
      if (emailDocId) {
        batch.set(
          db.collection(TRIAL_HISTORY_COLLECTION).doc(emailDocId),
          {
            kind,
            scope: 'email',
            promoType,
            uid: auth.uid,
            emailHash,
            source: 'account_deletion_preserve',
            preservedAt: nowServerTs,
          },
          { merge: true }
        );
      }
      for (const devHash of deviceHashSet) {
        const devDocId = makeTrialHistoryDocId(promoType, 'device', devHash);
        if (devDocId) {
          batch.set(
            db.collection(TRIAL_HISTORY_COLLECTION).doc(devDocId),
            {
              kind,
              scope: 'device',
              promoType,
              uid: auth.uid,
              ...(emailHash ? { emailHash } : {}),
              deviceHash: devHash,
              source: 'account_deletion_preserve',
              preservedAt: nowServerTs,
            },
            { merge: true }
          );
        }
      }
    }

    // 2. Firestore 유저 문서 및 FCM 토큰 삭제
    if (userSnap.exists) {
      batch.delete(userRef);
    }
    batch.delete(fcmRef);
    await batch.commit();

    // 3. Firebase Auth 계정 삭제 (서버 권한이므로 requires-recent-login 반쪽 탈퇴 없음)
    try {
      await admin.auth().deleteUser(auth.uid);
    } catch (authErr) {
      if (authErr && authErr.code !== 'auth/user-not-found') {
        throw authErr;
      }
    }

    res.status(200).json({ ok: true });
  } catch (err) {
    sendApiError(res, err, 'deleteUserAccount');
  }
});

/**
 * 1회성 관리자 전용: 기존 체험/프로모션 사용 유저의 이메일 해시를 trial_history로 일괄 백필
 */
exports.backfillTrialHistory = onRequest({ cors: true }, async (req, res) => {
  if (req.method !== 'POST') {
    res.status(405).json({ ok: false, code: 'METHOD_NOT_ALLOWED', message: 'POST 요청만 지원합니다.' });
    return;
  }

  try {
    const auth = await verifyBearerAuth(req);
    const callerSnap = await db.collection('users').doc(auth.uid).get();
    if (!callerSnap.exists || callerSnap.data()?.isAdmin !== true) {
      throw new ApiError(403, 'FORBIDDEN', '관리자 권한이 필요합니다.');
    }

    const body = req.body && typeof req.body === 'object' ? req.body : {};
    const dryRun = body.dryRun === true;

    const usersSnap = await db.collection('users').get();
    const writes = [];
    let launchTrialUsers = 0;
    let promoUsers = 0;

    usersSnap.forEach((docSnap) => {
      const data = docSnap.data() || {};
      const usedTypes = Array.isArray(data.usedPromotionTypes)
        ? data.usedPromotionTypes.map(String)
        : [];
      if (usedTypes.length === 0) return;

      if (usedTypes.includes('launch_trial')) launchTrialUsers++;
      if (usedTypes.some((t) => t !== 'launch_trial')) promoUsers++;

      const emailHash = computeEmailHash(data.email || '');
      const deviceHashes = new Set();
      const d1 = extractServerDeviceHash(data.lastTrialDeviceHash);
      const d2 = extractServerDeviceHash(data.lastPromoDeviceHash);
      if (d1) deviceHashes.add(d1);
      if (d2) deviceHashes.add(d2);

      for (const promoType of usedTypes) {
        const kind = promoType === 'launch_trial' ? 'launch_trial' : 'promo_code';
        const emailDocId = makeTrialHistoryDocId(promoType, 'email', emailHash);
        if (emailDocId) {
          writes.push({
            docId: emailDocId,
            payload: {
              kind,
              scope: 'email',
              promoType,
              uid: docSnap.id,
              emailHash,
              source: 'admin_backfill',
              backfilledAt: admin.firestore.FieldValue.serverTimestamp(),
            },
          });
        }
        for (const devHash of deviceHashes) {
          const devDocId = makeTrialHistoryDocId(promoType, 'device', devHash);
          if (devDocId) {
            writes.push({
              docId: devDocId,
              payload: {
                kind,
                scope: 'device',
                promoType,
                uid: docSnap.id,
                ...(emailHash ? { emailHash } : {}),
                deviceHash: devHash,
                source: 'admin_backfill',
                backfilledAt: admin.firestore.FieldValue.serverTimestamp(),
              },
            });
          }
        }
      }
    });

    let writtenDocs = 0;
    if (!dryRun && writes.length > 0) {
      for (let i = 0; i < writes.length; i += 400) {
        const chunk = writes.slice(i, i + 400);
        const batch = db.batch();
        for (const item of chunk) {
          batch.set(
            db.collection(TRIAL_HISTORY_COLLECTION).doc(item.docId),
            item.payload,
            { merge: true }
          );
        }
        await batch.commit();
        writtenDocs += chunk.length;
      }
    }

    res.status(200).json({
      ok: true,
      dryRun,
      scannedUsers: usersSnap.size,
      launchTrialUsers,
      promoUsers,
      preparedDocs: writes.length,
      writtenDocs,
    });
  } catch (err) {
    sendApiError(res, err, 'backfillTrialHistory');
  }
});
