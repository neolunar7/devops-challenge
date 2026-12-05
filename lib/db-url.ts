import { readFileSync } from 'node:fs'

// POSTGRES_PRISMA_URL_FILE (a mounted secret) wins over POSTGRES_PRISMA_URL.
export function databaseUrl(): string | undefined {
  const file = process.env.POSTGRES_PRISMA_URL_FILE
  return file ? readFileSync(file, 'utf8').trim() : process.env.POSTGRES_PRISMA_URL
}
