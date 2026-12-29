import type { FastifyInstance } from 'fastify'
import { sql } from 'kysely'
import type { DbClient } from '../db/client.js'

export async function healthRoutes(app: FastifyInstance, opts: { db: DbClient }) {
  app.get('/health', async () => ({ status: 'ok' }))

  app.get('/health/ready', async (_request, reply) => {
    await sql`SELECT 1`.execute(opts.db)
    return reply.send({ status: 'ready' })
  })
}
