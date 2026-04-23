/**
 * One-time: create fss_demo DB, indexes, and 100_000 UPI accounts @ ₹100_000.
 * upiId: user_0@upi … user_99999@upi (indices 0–99_999).
 * Usage: MONGO_URI='mongodb://.../?replicaSet=rs0&w=majority' node seed.mjs
 *
 * Inserts in chunks to limit Node heap use (not one giant array of 100k docs).
 */
import { MongoClient } from 'mongodb';

const uri = process.env.MONGO_URI;
if (!uri) {
  console.error('Set MONGO_URI (include replicaSet= and w=majority for transactions).');
  process.exit(1);
}

const ACCOUNT_TOTAL = 100_000;
const INSERT_CHUNK = 2_000;

const DB = 'fss_demo';
const ACC = 'accounts';
const PAY = 'payments';

const client = new MongoClient(uri);
await client.connect();
const db = client.db(DB);

await db.collection(PAY).drop().catch(() => {});
await db.collection(ACC).drop().catch(() => {});

await db.createCollection(ACC);
await db.createCollection(PAY);

await db.collection(ACC).createIndex({ upiId: 1 }, { unique: true });
await db.collection(ACC).createIndex({ updatedAt: -1 });
await db.collection(PAY).createIndex({ updatedAt: -1 });
await db.collection(PAY).createIndex({ 'payer.upiId': 1, createdAt: -1 });

const now = new Date();
let inserted = 0;

for (let offset = 0; offset < ACCOUNT_TOTAL; offset += INSERT_CHUNK) {
  const end = Math.min(offset + INSERT_CHUNK, ACCOUNT_TOTAL);
  const batch = [];
  for (let i = offset; i < end; i++) {
    batch.push({
      upiId: `user_${i}@upi`,
      balance: 100_000,
      currency: 'INR',
      version: 0,
      lastPaymentId: null,
      updatedAt: now,
    });
  }
  await db.collection(ACC).insertMany(batch, { ordered: false });
  inserted += batch.length;
  if (inserted % 20_000 === 0 || inserted === ACCOUNT_TOTAL) {
    console.log(`  inserted ${inserted} / ${ACCOUNT_TOTAL} accounts…`);
  }
}

const n = await db.collection(ACC).countDocuments();
console.log(`Seeded ${n} accounts in ${DB}.${ACC} (expected ${ACCOUNT_TOTAL}).`);
await client.close();
