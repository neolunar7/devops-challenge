import prisma from './prisma'

// Times the query here, outside any component: React components must be pure,
// and timing inside <Table> measured nothing (it always showed 0ms).
export async function fetchCurrencies() {
  const start = performance.now()
  const currencies = await prisma.currencies.findMany()
  return { currencies, durationMs: Math.round(performance.now() - start) }
}

export const broken: number = "not a number";
