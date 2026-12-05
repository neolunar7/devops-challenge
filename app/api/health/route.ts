// Liveness, readiness and load balancer health check. Must not touch the DB.
export function GET() {
  return Response.json({ status: 'ok', version: process.env.APP_VERSION ?? 'unknown' })
}
