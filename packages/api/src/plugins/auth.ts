import type { FastifyReply, FastifyRequest } from 'fastify'
import crypto from 'node:crypto'
import type { DbClient } from '../db/client.js'

export const SESSION_COOKIE_NAME = 'wms_session'
const DEFAULT_TTL_MS = 1000 * 60 * 60 * 24 * 7

export function hashSessionToken(rawToken: string): string {
  return crypto.createHash('sha256').update(rawToken).digest('hex')
}

export async function createSession(
  db: DbClient,
  userId: string,
  ttlMs = DEFAULT_TTL_MS,
): Promise<{ rawToken: string; expiresAt: Date }> {
  const rawToken = crypto.randomBytes(32).toString('base64url')
  const expiresAt = new Date(Date.now() + ttlMs)

  await db
    .insertInto('sessions')
    .values({
      user_id: userId,
      token_hash: hashSessionToken(rawToken),
      expires_at: expiresAt,
    })
    .execute()

  return { rawToken, expiresAt }
}

export async function revokeSessionByRawToken(db: DbClient, rawToken: string): Promise<void> {
  await db
    .updateTable('sessions')
    .set({ revoked_at: new Date() })
    .where('token_hash', '=', hashSessionToken(rawToken))
    .where('revoked_at', 'is', null)
    .execute()
}

export function createRequireAuth(db: DbClient) {
  return async function requireAuth(request: FastifyRequest, reply: FastifyReply) {
    const rawToken = request.cookies?.[SESSION_COOKIE_NAME]
    if (!rawToken) {
      return reply.status(401).send({ error: 'UNAUTHORIZED', message: 'Missing session.' })
    }

    const now = new Date()
    const row = await db
      .selectFrom('sessions as s')
      .innerJoin('users as u', 'u.id', 's.user_id')
      .select([
        's.id as session_id',
        's.expires_at',
        's.revoked_at',
        's.last_seen_at',
        'u.id as user_id',
        'u.public_id as user_public_id',
        'u.is_active',
        'u.deleted_at',
      ])
      .where('s.token_hash', '=', hashSessionToken(rawToken))
      .executeTakeFirst()

    if (
      !row ||
      row.revoked_at !== null ||
      new Date(row.expires_at) <= now ||
      row.deleted_at !== null ||
      !row.is_active
    ) {
      return reply.status(401).send({
        error: 'UNAUTHORIZED',
        message: 'Invalid or expired session.',
      })
    }

    const grants = await db
      .selectFrom('user_roles as ur')
      .innerJoin('roles as r', 'r.id', 'ur.role_id')
      .leftJoin('locations as l', 'l.id', 'ur.warehouse_id')
      .select(['r.code as role_code', 'l.public_id as warehouse_public_id'])
      .where('ur.user_id', '=', row.user_id)
      .execute()

    const roles = [...new Set(grants.map((g) => g.role_code))]
    const warehousePublicIds = [
      ...new Set(
        grants
          .map((g) => g.warehouse_public_id)
          .filter((id): id is string => typeof id === 'string' && id.length > 0),
      ),
    ]

    request.auth = {
      userPublicId: row.user_public_id,
      actorId: String(row.user_id),
      sessionId: String(row.session_id),
      roles,
      warehousePublicIds,
    }

    // Touch last_seen_at at most once per minute to avoid write amplification
    if (now.getTime() - new Date(row.last_seen_at).getTime() > 60_000) {
      void db
        .updateTable('sessions')
        .set({ last_seen_at: now })
        .where('id', '=', row.session_id)
        .execute()
    }
  }
}
