import { Pool } from 'pg'
import { PrismaPg } from '@prisma/adapter-pg'
import { PrismaClient } from '@/prisma/generated/client'
import { databaseUrl } from './db-url'

const pool = new Pool({
  connectionString: databaseUrl(),
  max: Number(process.env.DB_POOL_MAX ?? 10),
  // Fail well inside the load balancer's 30 s backend timeout: a blocked query
  // or a full pool otherwise holds the request until the LB answers 504.
  connectionTimeoutMillis: 5_000,
  statement_timeout: 5_000,
})
const adapter = new PrismaPg(pool)

declare global {
  var prisma: PrismaClient | undefined
}

const prisma = global.prisma || new PrismaClient({ adapter })

if (process.env.NODE_ENV === 'development') global.prisma = prisma

export default prisma
