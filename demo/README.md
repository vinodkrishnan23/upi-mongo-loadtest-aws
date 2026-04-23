# FSS MongoDB payment demo (3K TPS story)

**Repo setup / credentials:** For Terraform tfvars and git safety, see the [repository root README](../README.md).

This folder is a **demo artefact**: k6 drives **multi-document transactions** against MongoDB (3 writes per payment), metrics land in **InfluxDB 1.8**, and **Grafana** answers the questions an FSS audience asks.

## The three numbers (say these verbatim)

1. **Sustained TPS** — “We are processing **3,000 payments per second** — your stated peak API load — **held for 15 minutes** in the sustained phase without engineered backoff.”
2. **p99 latency** — “**99%** of full payment transactions — **debit account, credit account, insert payment with embedded ledger** — finish in **under your 20ms write SLA** during the measurement window (warmup excluded).”
3. **DB ops ratio** — “At the same **3,000 payments/sec**, a classic relational decomposition is **30,000 DB ops/sec** (10×). This model is **9,000 DB ops/sec** (3×). Same business throughput, **one-third** the database work — smaller tier headroom.”

## Data model (why 10 becomes 3)

| Collection   | Role |
|-------------|------|
| `fss_demo.accounts` | One doc per UPI (`upiId`, `balance`, `version` optimistic lock, `lastPaymentId`, `updatedAt`). |
| `fss_demo.payments` | One doc per payment: payer/payee/fees/channel/device + **`ledger` array** (DEBIT, CREDIT, FEE lines) **embedded** — no separate ledger collection. |

Each successful payment uses **one transaction**: **two `updateOne` on accounts** + **one `insert` on payments`** ⇒ **3** replicated writes. A relational-style storyboard is **10** touches for the same story — the Grafana panel compares **cumulative counters** (`+10` vs `+3` per payment) turned into **ops/sec**.

## Architecture

```
k6 (xk6-mongo) ──writes──► MongoDB replica set (w=majority, txn)
        │
        └──► InfluxDB 1.8 (K6_OUT + sparse payment_feed lines)
                  ▲
Grafana ──────────┘  (imported dashboard + k6 datasource)
```

## Quick start (~10 minutes, after Mongo is reachable)

1. **Start metrics stack**

   ```bash
   cd demo
   docker compose up -d
   ```

   - Grafana: http://localhost:3000 — `admin` / `admin`
   - InfluxDB: http://localhost:8086 — database **`k6`** is created by compose

2. **Seed MongoDB** (once per environment)

   ```bash
   cd demo/seed
   npm ci
   MONGO_URI='mongodb://USER:PASS@host1:27017,host2:27017,host3:27017/fss_demo?authSource=admin&replicaSet=rs0&w=majority' node seed.mjs
   ```

3. **Build custom k6** (includes [GhMartingit/xk6-mongo](https://github.com/GhMartingit/xk6-mongo))

   ```bash
   cd demo
   docker compose --profile load build k6
   ```

4. **Run load** (total scripted phases ≈ **28 minutes**: 3m warmup + 15m sustained + 10m ramp)

   ```bash
   MONGO_URI='mongodb://USER:PASS@.../?authSource=admin&replicaSet=rs0&w=majority' docker compose --profile load up k6
   ```

5. **Open dashboard** — Grafana → **Dashboards** → **FSS Mongo payment demo**.

### k6 scenarios (story, not a flat blast)

| Phase | Executor | Purpose |
|-------|-----------|---------|
| **A — Warmup** | 0 → 1,000 payments/s over **3 min** | WiredTiger + working set; **latency not used in deck** (script does not append to `payment_duration_measured`). |
| **B — Sustained** | **3,000/s for 15 min** | **Numbers for the customer** — p50/p95/p99 and success rate. |
| **C — Headroom** | 3,000 → 8,000/s over **10 min** | Find where p99 crosses the SLA; shows 3K is **comfort**, not ceiling. |

Threshold in script: `payment_duration_measured` **p(99) < 20ms** (tune if your network path adds RTT; the script measures **client-side round trip** including driver + network).

### Panel 6 (live feed)

k6’s Influx output does not stream arbitrary documents. The script optionally **POSTs sparse line protocol** (`payment_feed` measurement) when `DEMO_INFLUX_WRITE` is set (compose sets it to `http://influxdb:8086`). Sampling is **~0.2%** of commits to avoid cardinality blow-ups; increase the probability in `payment-scenarios.js` if you want a busier table for a room-only run.

## Destroy after demo

- Drop DB: `db.getSiblingDB('fss_demo').dropDatabase()` (or destroy the Terraform stack / Atlas cluster per your policy).
- `docker compose down -v` to wipe local Influx/Grafana volumes.

## Files

| Path | Purpose |
|------|---------|
| `docker-compose.yml` | InfluxDB + Grafana; optional `k6` service (`--profile load`). |
| `k6/Dockerfile` | Builds `k6` v0.55 + xk6-mongo. |
| `k6/payment-scenarios.js` | Scenarios + transaction + custom counters for the ratio panel. |
| `seed/` | Creates collections, indexes, **100,000** accounts @ ₹100,000 (`user_0@upi`–`user_99999@upi`). |
| `grafana/provisioning/` | Datasource + dashboard loader. |
| `grafana/dashboards/fss-demo.json` | Six panels aligned to the brief. |

## Notes

- **Replica set required** for transactions (your 3-node Enterprise RS is correct).
- **Atlas M50** vs self-managed: only the URI changes; keep **`w=majority`** in the connection string.
- If Grafana shows **empty** series names, open **Explore** and run `SHOW MEASUREMENTS` — k6 Influx field names occasionally differ by k6 minor version; adjust the three latency queries (`med`, `p(95)`, `p(99)`) to match your export.
