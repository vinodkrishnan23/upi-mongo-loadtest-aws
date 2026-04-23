/**
 * FSS payment demo — three scenarios, MongoDB replica set, w=majority + multi-doc txn.
 * Requires custom k6 binary: GhMartingit/xk6-mongo (see ../k6/Dockerfile).
 *
 * Env: MONGO_URI (replica set + credentials), optional DEMO_INFLUX_WRITE
 *
 * Connection management:
 *   newClient() runs at module load time (init context) — once per VU runtime.
 *   preAllocatedVUs is kept LOW (20/30/50) so only that many connections open
 *   at startup. k6 allocates additional VU runtimes lazily as arrival rate
 *   increases, spreading connection creation over time rather than spiking
 *   all at init. maxVUs is the ceiling k6 can reach during the test.
 *
 *   At p50=6ms, 3000 TPS needs ~18 active VUs. preAllocatedVUs:30 gives
 *   comfortable headroom without flooding Atlas at startup.
 */

import xk6_mongo from 'k6/x/mongo';
import http from 'k6/http';
import { check, sleep } from 'k6';
import { Counter, Rate, Trend } from 'k6/metrics';

const DB  = 'fss_demo';
const ACC = 'accounts';
const PAY = 'payments';

const paymentDuration    = new Trend('payment_duration', true);
const relationalDbOps    = new Counter('relational_db_ops_theoretical');
const mongoDbOps         = new Counter('mongo_db_ops_actual');
const paymentSuccessRate = new Rate('payment_success_rate');
const insufficientFunds  = new Counter('insufficient_funds');
const writeConflicts     = new Counter('write_conflicts');
const paymentErrors      = new Counter('payment_errors');

// ── Module-level client — created once per VU runtime (init context) ─────────
// Each VU runtime loads this module once and holds one client for its lifetime.
// maxPoolSize:1 → one connection per VU runtime.
// Total connections = however many VU runtimes k6 has allocated at any moment.
// Kept low via preAllocatedVUs in scenario config below.
const client = xk6_mongo.newClient(__ENV.MONGO_URI || '', {
  maxPoolSize:              1,
  minPoolSize:              0,
  serverSelectionTimeoutMS: 5000,
  connectTimeoutMS:         5000,
  socketTimeoutMS:          10000,
});

// ─────────────────────────────────────────────────────────────────────────────

function num(v) {
  if (v == null) return 0;
  if (typeof v === 'number') return v;
  if (typeof v === 'object' && v.$numberDouble != null) return Number(v.$numberDouble);
  if (typeof v === 'object' && v.$numberInt   != null) return Number(v.$numberInt);
  if (typeof v === 'object' && v.$numberLong  != null) return Number(v.$numberLong);
  return Number(v);
}

function maybeWriteFeed(payer, payee, amount, ms) {
  const base = __ENV.DEMO_INFLUX_WRITE;
  if (!base || Math.random() > 0.002) return;
  const payerS = String(payer).replace(/"/g, "'");
  const payeeS = String(payee).replace(/"/g, "'");
  const body = `payment_feed,vu=${__VU} payer="${payerS}",payee="${payeeS}",amount=${Math.floor(amount)}i,ms=${Math.floor(ms)}i ${Date.now()}000000`;
  http.post(`${base.replace(/\/$/, '')}/write?db=k6&precision=ns`, body, {
    headers: { 'Content-Type': 'application/octet-stream' },
    timeout: '2s',
  });
}

function isRetryableErr(e) {
  const s = String(e && e.message != null ? e.message : e);
  return (
    s.includes('WriteConflict') ||
    s.includes('TransientTransactionError') ||
    s.includes('PAYER_DEBIT_RACE') ||
    s.includes('DEBIT_MATCHED_ZERO')
  );
}

function safeAbortSession(session) {
  try { session.abortTransaction(); } catch (_) {}
}

function safeEndSession(session) {
  try { session.endSession(); } catch (_) {}
}

function runPayment(phase) {
  const tags       = { phase };
  const blockStart = Date.now();
  const amount     = 5 + Math.floor(Math.random() * 45);

  // Must match demo/seed/seed.mjs ACCOUNT_TOTAL (100_000 accounts: user_0@upi … user_99999@upi).
  const POOL     = 100_000;
  const salt     = Math.floor(__ITER / 1000) * 13;
  const payerIdx = (__VU * 7 + __ITER + salt) % POOL;
  const payeeIdx = (payerIdx + 1337) % POOL;
  const payerUpi = `user_${payerIdx}@upi`;
  const payeeUpi = `user_${payeeIdx}@upi`;
  const paymentId = `pay_${__VU}_${__ITER}_${blockStart}`;

  const platformFee  = 1;
  const gst          = 0.18;
  const MAX_ATTEMPTS = 3;

  let committed    = false;
  let insufficient = false;
  let fatalErr     = null;

  for (let attempt = 0; attempt < MAX_ATTEMPTS && !committed && !insufficient; attempt++) {
    if (attempt > 0) {
      sleep((10 * Math.pow(2, attempt - 1)) / 1000); // 10ms, then 20ms
    }

    const session = client.startSession();

    try {
      session.startTransaction();

      const now = new Date().toISOString();

      // Op 1: Debit payer — balance check atomic inside filter
      const debitRes = session.updateOne(
        DB, ACC,
        { upiId: payerUpi, balance: { $gte: amount } },
        {
          $inc: { balance: -amount, version: 1 },
          $set: { lastPaymentId: paymentId, updatedAt: now },
        },
      );

      if (debitRes != null && num(debitRes.matchedCount) === 0) {
        insufficient = true;
        throw new Error('INSUFFICIENT_FUNDS');
      }

      // Op 2: Credit payee
      session.updateOne(
        DB, ACC,
        { upiId: payeeUpi },
        {
          $inc: { balance: amount, version: 1 },
          $set: { lastPaymentId: paymentId, updatedAt: now },
        },
      );

      // Op 3: Insert payment with embedded ledger
      session.insert(DB, PAY, {
        _id:       paymentId,
        paymentId,
        status:    'SETTLED',
        payer:     { upiId: payerUpi, bank: 'DEMO_BANK', debitedAmount: amount },
        payee:     { upiId: payeeUpi, bank: 'DEMO_BANK', creditedAmount: amount },
        fees:      { platformFee, gst },
        channel:   'UPI',
        deviceId:  `k6-vu-${__VU}`,
        createdAt: now,
        updatedAt: now,
        ledger: [
          { type: 'DEBIT',  account: payerUpi, amount, currency: 'INR' },
          { type: 'CREDIT', account: payeeUpi, amount, currency: 'INR' },
          { type: 'FEE',    platformFee, gst,          currency: 'INR' },
        ],
      });

      session.commitTransaction();
      committed = true;
      paymentSuccessRate.add(true, tags);

    } catch (e) {
      safeAbortSession(session);

      if (insufficient) {
        insufficientFunds.add(1, tags);
        break;
      }

      const retryable = isRetryableErr(e);
      if (retryable && attempt < MAX_ATTEMPTS - 1) {
        writeConflicts.add(1, tags);
        continue;
      }

      paymentErrors.add(1, tags);
      paymentSuccessRate.add(false, tags);
      fatalErr = retryable ? null : e;
      break;

    } finally {
      safeEndSession(session);
    }
  }

  const ms = Date.now() - blockStart;

  if (committed) {
    mongoDbOps.add(3, tags);
    relationalDbOps.add(10, tags);
    maybeWriteFeed(payerUpi, payeeUpi, amount, ms);
  }

  if (phase !== 'warmup') {
    paymentDuration.add(ms, tags);
  }

  check(null, { 'payment committed': () => committed }, tags);

  if (fatalErr) throw fatalErr;
  return { ok: committed, insufficient, ms };
}

export function warmupPayment()    { runPayment('warmup');    }
export function sustainedPayment() { runPayment('sustained'); }
export function ceilingPayment()   { runPayment('ceiling');   }

export const options = {
  summaryTrendStats: ['avg', 'min', 'med', 'max', 'p(90)', 'p(95)', 'p(99)'],

  thresholds: {
    'payment_success_rate{phase:sustained}': ['rate>0.999'],
    'payment_duration{phase:sustained}':     ['p(95)<15', 'p(99)<20'],
  },

  scenarios: {
    warmup: {
      executor:        'ramping-arrival-rate',
      startRate:       0,
      timeUnit:        '1s',
      // Keep preAllocatedVUs LOW — each pre-allocated VU opens a connection at init.
      // 20 connections opened at startup, more added lazily as rate climbs.
      preAllocatedVUs: 20,
      maxVUs:          300,
      stages: [{ target: 2000, duration: '3m' }],
      exec:            'warmupPayment',
      startTime:       '0s',
    },
    sustained: {
      executor:        'constant-arrival-rate',
      rate:            6000,
      timeUnit:        '1s',
      duration:        '15m',
      // At p50=6ms, 3000 TPS needs ~18 active VUs.
      // preAllocatedVUs:30 = 30 connections ready at scenario start.
      // maxVUs:500 = ceiling if latency spikes and more VUs are needed.
      preAllocatedVUs: 30,
      maxVUs:          500,
      exec:            'sustainedPayment',
      startTime:       '3m',
    },
    ceiling: {
      executor:        'ramping-arrival-rate',
      startRate:       6000,
      timeUnit:        '1s',
      preAllocatedVUs: 50,
      maxVUs:          1000,
      stages: [{ target: 16000, duration: '10m' }],
      exec:            'ceilingPayment',
      startTime:       '18m',
    },
  },

  discardResponseBodies: true,
};

export default function () {}