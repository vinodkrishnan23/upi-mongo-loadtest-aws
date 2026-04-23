/**
 * FSS payment demo — three scenarios, MongoDB replica set, w=majority + multi-doc txn.
 * Requires custom k6 binary: GhMartingit/xk6-mongo (see ../k6/Dockerfile).
 *
 * Env: MONGO_URI (replica set + credentials), optional DEMO_INFLUX_WRITE (e.g. http://influxdb:8086) for sparse payment_feed rows.
 */
import xk6_mongo from 'k6/x/mongo';
import http from 'k6/http';
import { check } from 'k6';
import { sleep } from 'k6';
import { Counter, Rate, Trend } from 'k6/metrics';

const DB = 'fss_demo';
const ACC = 'accounts';
const PAY = 'payments';

const paymentDuration = new Trend('payment_duration', true);
const relationalDbOps = new Counter('relational_db_ops_theoretical');
const mongoDbOps = new Counter('mongo_db_ops_actual');
const paymentSuccessRate = new Rate('payment_success_rate');
const insufficientFunds = new Counter('insufficient_funds');
const writeConflicts = new Counter('write_conflicts');
const paymentErrors = new Counter('payment_errors');



function num(v) {
  if (v == null) return 0;
  if (typeof v === 'number') return v;
  if (typeof v === 'object' && v.$numberDouble != null) return Number(v.$numberDouble);
  if (typeof v === 'object' && v.$numberInt != null) return Number(v.$numberInt);
  if (typeof v === 'object' && v.$numberLong != null) return Number(v.$numberLong);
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
  try {
    session.abortTransaction();
  } catch (_) {
    /* ignore */
  }
}

function safeEndSession(session) {
  try {
    session.endSession();
  } catch (_) {
    /* ignore */
  }
}

/**
 * runPayment — fixed version
 *
 * Changes from previous version:
 *
 *  1. Removed pre-read findOne for payer balance — balance check moved
 *     entirely into updateOne filter. Eliminates the version/optimistic-lock
 *     race that was causing DEBIT_MATCHED_ZERO errors.
 *
 *  2. Removed post-debit findOne verification — it was always passing inside
 *     the transaction's own snapshot (reads own writes) and added an
 *     unnecessary 4th DB op per payment.
 *
 *  3. Removed payee findOne — no purpose, adds a 5th DB op.
 *
 *  4. Fixed incorrect insufficient_funds catch on findOne — connection
 *     errors are now retried, not counted as business-logic failures.
 *
 *  5. Separated check metric — committed only. insufficient_funds no
 *     longer masks failures in the check percentage.
 *
 *  Result: exactly 3 DB ops per payment (debit updateOne, credit updateOne,
 *  payments insertOne). The theoretical relational counter stays at 10.
 */

function runPayment(phase) {
  const tags       = { phase };
  const blockStart = Date.now();
  const amount     = 5 + Math.floor(Math.random() * 45);

  const POOL     = 10000;
  const payerIdx = (__VU * 7 + __ITER) % POOL;
  const payeeIdx = (payerIdx + 1337) % POOL;
  const payerUpi = `user_${payerIdx}@upi`;
  const payeeUpi = `user_${payeeIdx}@upi`;
  const paymentId = `pay_${__VU}_${__ITER}_${blockStart}`;

  const platformFee = 1;
  const gst         = 0.18;
  const MAX_ATTEMPTS = 3;

  let committed   = false;
  let insufficient = false;
  let fatalErr    = null;

  for (let attempt = 0; attempt < MAX_ATTEMPTS && !committed && !insufficient; attempt++) {
    // Exponential backoff on retries only — no sleep on first attempt
    if (attempt > 0) {
      sleep((10 * Math.pow(2, attempt - 1)) / 1000); // 10ms, 20ms
    }
    const client = xk6_mongo.newClient(__ENV.MONGO_URI || '');
    const session = client.startSession();
    try {
      session.startTransaction();

      const now = new Date().toISOString();

      // ── Op 1: Debit payer ─────────────────────────────────────────────────
      // Balance check is INSIDE the filter — atomic with the debit.
      // No pre-read. No version field. No window for a race.
      // matchedCount === 0 means: account not found OR balance < amount.
      const debitRes = session.updateOne(
        DB,
        ACC,
        { upiId: payerUpi, balance: { $gte: amount } },
        {
          $inc: { balance: -amount, version: 1 },
          $set: { lastPaymentId: paymentId, updatedAt: now },
        },
      );

      if (debitRes != null && num(debitRes.matchedCount) === 0) {
        // Could be: account does not exist, or balance too low.
        // Either way, not retryable — treat as insufficient funds.
        insufficient = true;
        throw new Error('INSUFFICIENT_FUNDS');
      }

      // ── Op 2: Credit payee ────────────────────────────────────────────────
      session.updateOne(
        DB,
        ACC,
        { upiId: payeeUpi },
        {
          $inc: { balance: amount, version: 1 },
          $set: { lastPaymentId: paymentId, updatedAt: now },
        },
      );

      // ── Op 3: Insert payment record with embedded ledger ──────────────────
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
          { type: 'FEE',    platformFee, gst, currency: 'INR' },
        ],
      });

      session.commitTransaction();
      committed = true;
      paymentSuccessRate.add(true, tags);

    } catch (e) {
      safeAbortSession(session);

      if (insufficient) {
        // Business logic — do not retry, do not count as error
        insufficientFunds.add(1, tags);
        break;
      }

      const retryable = isRetryableErr(e);

      if (retryable && attempt < MAX_ATTEMPTS - 1) {
        writeConflicts.add(1, tags);
        continue; // retry with backoff
      }

      // Non-retryable, or retries exhausted — real failure
      paymentErrors.add(1, tags);
      paymentSuccessRate.add(false, tags);
      fatalErr = retryable ? null : e; // don't surface retryable errors as fatal
      break;

    } finally {
      safeEndSession(session);
    }
  }

  const ms = Date.now() - blockStart;

  if (committed) {
    mongoDbOps.add(3, tags);           // actual: debit + credit + insert
    relationalDbOps.add(10, tags);     // theoretical: what FSS runs today
    maybeWriteFeed(payerUpi, payeeUpi, amount, ms);
  }

  if (phase !== 'warmup') {
    paymentDuration.add(ms, tags);
  }

  // Check strictly reflects committed payments only.
  // insufficient_funds is business logic, not counted here.
  check(null, { 'payment committed': () => committed }, tags);

  if (fatalErr) {
    throw fatalErr;
  }

  return { ok: committed, insufficient, ms };
}

export function warmupPayment() {
  runPayment('warmup');
}

export function sustainedPayment() {
  runPayment('sustained');
}

export function ceilingPayment() {
  runPayment('ceiling');
}

export const options = {
  // Show p(99) (and other percentiles) for every Trend in the end-of-test summary.
  summaryTrendStats: ['avg', 'min', 'med', 'max', 'p(90)', 'p(95)', 'p(99)'],

  // SLA applies to sustained only; ceiling is stress (no threshold); warmup is ramp-in.
  thresholds: {
    'payment_success_rate{phase:sustained}': ['rate>0.999'],
    'payment_duration{phase:sustained}': ['p(95)<15', 'p(99)<20'],
  },

  scenarios: {
    warmup: {
      executor: 'ramping-arrival-rate',
      startRate: 0,
      timeUnit: '1s',
      preAllocatedVUs: 400,
      maxVUs: 2000,
      stages: [{ target: 1000, duration: '3m' }],
      exec: 'warmupPayment',
      startTime: '0s',
    },
    sustained: {
      executor: 'constant-arrival-rate',
      rate: 3000,
      timeUnit: '1s',
      duration: '15m',
      preAllocatedVUs: 2000,
      maxVUs: 6000,
      exec: 'sustainedPayment',
      startTime: '3m',
    },
    ceiling: {
      executor: 'ramping-arrival-rate',
      startRate: 3000,
      timeUnit: '1s',
      preAllocatedVUs: 3000,
      maxVUs: 8000,
      stages: [{ target: 8000, duration: '10m' }],
      exec: 'ceilingPayment',
      startTime: '18m',
    },
  },
  discardResponseBodies: true,
};

export default function () {}
