import prisma from './prisma'

type Currency = Awaited<ReturnType<typeof prisma.currencies.findMany>>[number]

// What the page can show. `stale` is the last good result this pod fetched,
// served while the database is failing over or blocked.
export type Prices =
  | { kind: 'fresh'; currencies: Currency[]; durationMs: number }
  | { kind: 'stale'; currencies: Currency[]; asOf: Date }
  | { kind: 'unavailable' }

// Retries for errors seen during a Cloud SQL HA failover: the old primary
// drops pooled connections ("Connection terminated unexpectedly"), and the new
// one refuses queries while it starts (57P03) or shuts down (57P01/57P02).
// Timeouts (57014, pool wait) are not retried: they already used 5 s.
const RETRY_BUDGET_MS = Number(process.env.DB_RETRY_BUDGET_MS ?? 2000)
// Oldest result worth showing instead of an error. 0 turns the fallback off.
const STALE_MAX_AGE_MS = Number(process.env.DB_STALE_MAX_AGE_MS ?? 15 * 60_000)

const TRANSIENT = /Connection terminated unexpectedly|ECONNRESET|Code: `57P0[123]`/

function isTransient(error: unknown): boolean {
  for (let e = error; e instanceof Error; e = e.cause) {
    if (TRANSIENT.test(e.message)) return true
  }
  return false
}

// After a failure, serve the last good result without touching the DB for a
// moment, then let one request at a time probe it. Otherwise every request
// waits out the 5 s timeout while the database is failing over.
const BACKOFF_MS = 3000

let lastGood: { currencies: Currency[]; at: Date } | null = null
let degraded = false
let skipDbUntil = 0
let probing = false

function stale(): Prices | null {
  if (!lastGood || Date.now() - lastGood.at.getTime() > STALE_MAX_AGE_MS) return null
  return { kind: 'stale', currencies: lastGood.currencies, asOf: lastGood.at }
}

async function queryWithRetry(): Promise<Currency[]> {
  const deadline = Date.now() + RETRY_BUDGET_MS
  for (let delayMs = 100; ; delayMs *= 2) {
    try {
      return await prisma.currencies.findMany()
    } catch (error) {
      if (!isTransient(error) || Date.now() + delayMs > deadline) throw error
      console.warn(`transient DB error, retrying in ${delayMs} ms: ${(error as Error).message.split('\n')[0]}`)
      await new Promise((r) => setTimeout(r, delayMs))
    }
  }
}

export async function fetchCurrencies(): Promise<Prices> {
  if (degraded && (probing || Date.now() < skipDbUntil)) {
    const cached = stale()
    if (cached) return cached
  }
  const start = performance.now()
  const isProbe = degraded
  if (isProbe) probing = true
  try {
    const currencies = await queryWithRetry()
    lastGood = { currencies, at: new Date() }
    degraded = false
    return { kind: 'fresh', currencies, durationMs: Math.round(performance.now() - start) }
  } catch (error) {
    console.error('DB query failed, serving fallback:', error)
    degraded = true
    skipDbUntil = Date.now() + BACKOFF_MS
    return stale() ?? { kind: 'unavailable' }
  } finally {
    if (isProbe) probing = false
  }
}
