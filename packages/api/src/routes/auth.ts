import type { FastifyInstance } from 'fastify'
import { z } from 'zod'
import type { DbClient } from '../db/client.js'
import {
  createRequireAuth,
  createSession,
  revokeSessionByRawToken,
  SESSION_COOKIE_NAME,
} from '../plugins/auth.js'

const loginBodySchema = z.object({
  email: z.email().transform((v) => v.trim().toLowerCase()),
})

export async function authRoutes(
  app: FastifyInstance,
  opts: { db: DbClient; isProduction: boolean },
) {
  const requireAuth = createRequireAuth(opts.db)

  app.post('/auth/login', async (request, reply) => {
    const { email } = loginBodySchema.parse(request.body)

    const user = await opts.db
      .selectFrom('users')
      .select(['id', 'public_id', 'is_active', 'deleted_at'])
      .where('email', '=', email)
      .where('deleted_at', 'is', null)
      .executeTakeFirst()

    if (!user || !user.is_active) {
      return reply.status(401).send({ error: 'UNAUTHORIZED', message: 'Invalid credentials.' })
    }

    const { rawToken, expiresAt } = await createSession(opts.db, String(user.id))

    reply.setCookie(SESSION_COOKIE_NAME, rawToken, {
      httpOnly: true,
      sameSite: 'lax',
      secure: opts.isProduction,
      path: '/',
      expires: expiresAt,
    })

    return reply.status(200).send({
      userPublicId: user.public_id,
      expiresAt: expiresAt.toISOString(),
    })
  })

  app.post('/auth/logout', async (request, reply) => {
    const rawToken = request.cookies?.[SESSION_COOKIE_NAME]
    if (rawToken) {
      await revokeSessionByRawToken(opts.db, rawToken)
    }

    reply.clearCookie(SESSION_COOKIE_NAME, { path: '/' })
    return reply.status(204).send()
  })

  app.get('/auth/me', { preHandler: [requireAuth] }, async (request) => {
    const auth = request.auth!
    return {
      userPublicId: auth.userPublicId,
      sessionId: auth.sessionId,
      roles: auth.roles,
      warehousePublicIds: auth.warehousePublicIds,
    }
  })
}
