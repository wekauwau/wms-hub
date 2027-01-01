import cookie from '@fastify/cookie'
import cors from '@fastify/cors'
import sensible from '@fastify/sensible'
import Fastify from 'fastify'
import type { Env } from './config/env.js'
import { createDb, type DbClient } from './db/client.js'
import { registerErrorHandler } from './plugins/error-handler.js'
import { authRoutes } from './routes/auth.js'
import { healthRoutes } from './routes/health.js'
import { locationsRoutes } from './routes/locations.js'
import { scanRoutes } from './routes/scan.js'

export interface BuildAppOptions {
  env: Env
  db?: DbClient
  closeDbOnClose?: boolean
}

export async function buildApp(opts: BuildAppOptions) {
  const app = Fastify({
    logger: {
      level: opts.env.NODE_ENV === 'production' ? 'info' : 'debug',
    },
  })

  await app.register(cors, {
    origin: true,
  })
  await app.register(cookie)
  await app.register(sensible)

  const ownsDb = !opts.db
  const created = ownsDb ? createDb(opts.env.DATABASE_URL, opts.env.DB_POOL_MAX) : null
  const db = opts.db ?? created!.db

  if (ownsDb || opts.closeDbOnClose) {
    app.addHook('onClose', async () => {
      await db.destroy()
    })
  }

  registerErrorHandler(app)
  await app.register(healthRoutes, { db })
  await app.register(authRoutes, {
    db,
    isProduction: opts.env.NODE_ENV === 'production',
  })
  await app.register(scanRoutes, { db })
  await app.register(locationsRoutes, { db })

  return app
}
