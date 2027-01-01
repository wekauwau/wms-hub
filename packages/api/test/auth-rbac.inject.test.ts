import { sql } from 'kysely'
import assert from 'node:assert/strict'
import crypto from 'node:crypto'
import { after, before, describe, it } from 'node:test'
import { buildApp } from '../src/app.js'
import { loadEnv } from '../src/config/env.js'
import { runAsActor } from '../src/db/actor-tx.js'
import { createDb, type DbClient } from '../src/db/client.js'
import { createSession, SESSION_COOKIE_NAME } from '../src/plugins/auth.js'
import { createRequirePermission } from '../src/plugins/rbac.js'

describe('auth and rbac (app.inject)', () => {
  const env = loadEnv()
  let db: DbClient
  let app: Awaited<ReturnType<typeof buildApp>>

  let activeUserId: string
  let softDeletedUserId: string
  let globalViewerUserId: string
  let scopedOperatorUserId: string
  let warehouseAPublicId: string
  let warehouseBPublicId: string

  before(async () => {
    ;({ db } = createDb(env.DATABASE_URL, 4))
    app = await buildApp({ env, db })

    // Register a minimal test route to exercise requirePermission + runAsActor
    const requirePermission = createRequirePermission(db)
    app.get(
      '/test/warehouses/:warehouseId/probe',
      {
        preHandler: [
          async (req, reply) => {
            const { createRequireAuth } = await import('../src/plugins/auth.js')
            return createRequireAuth(db)(req, reply)
          },
          requirePermission('stock.read', {
            getWarehousePublicId: (req) => (req.params as { warehouseId?: string }).warehouseId,
          }),
        ],
      },
      async (req) => {
        const actorFromTx = await runAsActor(db, req, async (trx) => {
          const res = await sql<{ actor: string | null }>`
    SELECT current_setting('app.current_actor_id', true) AS actor
  `.execute(trx)
          return res.rows[0]?.actor ?? null
        })
        return { ok: true, actorFromTx }
      },
    )

    const suffix = crypto.randomBytes(4).toString('hex').toUpperCase()
    const emailSuffix = suffix.toLowerCase()

    const whA = await sql<{ public_id: string }>`
      INSERT INTO public.locations (parent_id, code, type, is_active)
      VALUES (NULL, ${`WH_A_${suffix}`}, 'warehouse', true)
      RETURNING public_id::text AS public_id
    `.execute(db)
    warehouseAPublicId = whA.rows[0]!.public_id

    const whB = await sql<{ public_id: string }>`
      INSERT INTO public.locations (parent_id, code, type, is_active)
      VALUES (NULL, ${`WH_B_${suffix}`}, 'warehouse', true)
      RETURNING public_id::text AS public_id
    `.execute(db)
    warehouseBPublicId = whB.rows[0]!.public_id

    const uActive = await sql<{ id: string }>`
      INSERT INTO public.users (email, full_name, is_active)
      VALUES (${`active.${emailSuffix}@example.com`}, 'Active User', true)
      RETURNING id::text AS id
    `.execute(db)
    activeUserId = uActive.rows[0]!.id

    const uDeleted = await sql<{ id: string }>`
      INSERT INTO public.users (email, full_name, is_active, deleted_at)
      VALUES (${`deleted.${emailSuffix}@example.com`}, 'Deleted User', true, now())
      RETURNING id::text AS id
    `.execute(db)
    softDeletedUserId = uDeleted.rows[0]!.id

    const uGlobal = await sql<{ id: string }>`
      INSERT INTO public.users (email, full_name, is_active)
      VALUES (${`global.${emailSuffix}@example.com`}, 'Global Reader', true)
      RETURNING id::text AS id
    `.execute(db)
    globalViewerUserId = uGlobal.rows[0]!.id

    const uScoped = await sql<{ id: string }>`
      INSERT INTO public.users (email, full_name, is_active)
      VALUES (${`scoped.${emailSuffix}@example.com`}, 'Scoped Reader', true)
      RETURNING id::text AS id
    `.execute(db)
    scopedOperatorUserId = uScoped.rows[0]!.id

    const permCode = 'stock.read'
    const roleCode = `reader_${emailSuffix}`

    await sql`
      INSERT INTO public.permissions (code, description)
      VALUES (${permCode}, 'Read stock')
      ON CONFLICT (code) DO NOTHING
    `.execute(db)

    await sql`
      INSERT INTO public.roles (code, description)
      VALUES (${roleCode}, 'Reader role')
      ON CONFLICT (code) DO NOTHING
    `.execute(db)

    await sql`
      INSERT INTO public.role_permissions (role_id, permission_id)
      SELECT r.id, p.id
      FROM public.roles r, public.permissions p
      WHERE r.code = ${roleCode} AND p.code = ${permCode}
      ON CONFLICT DO NOTHING
    `.execute(db)

    // Global grant (warehouse_id IS NULL)
    await sql`
      INSERT INTO public.user_roles (user_id, role_id, warehouse_id)
      SELECT ${globalViewerUserId}::bigint, r.id, NULL
      FROM public.roles r WHERE r.code = ${roleCode}
      ON CONFLICT DO NOTHING
    `.execute(db)

    // Scoped grant only for warehouse A
    await sql`
      INSERT INTO public.user_roles (user_id, role_id, warehouse_id)
      SELECT ${scopedOperatorUserId}::bigint, r.id, l.id
      FROM public.roles r, public.locations l
      WHERE r.code = ${roleCode} AND l.public_id = ${warehouseAPublicId}::uuid
      ON CONFLICT DO NOTHING
    `.execute(db)
  })

  after(async () => {
    await app.close()
  })

  it('rejects missing and invalid session cookies with 401', async () => {
    const missing = await app.inject({ method: 'GET', url: '/auth/me' })
    assert.equal(missing.statusCode, 401)

    const invalid = await app.inject({
      method: 'GET',
      url: '/auth/me',
      headers: { cookie: `${SESSION_COOKIE_NAME}=not-a-real-session` },
    })
    assert.equal(invalid.statusCode, 401)
  })

  it('rejects soft-deleted users with 401 even with a valid session row', async () => {
    const { rawToken } = await createSession(db, softDeletedUserId)
    const res = await app.inject({
      method: 'GET',
      url: '/auth/me',
      headers: { cookie: `${SESSION_COOKIE_NAME}=${rawToken}` },
    })
    assert.equal(res.statusCode, 401)
  })

  it('allows global grant on any warehouse and propagates actorId in tx', async () => {
    const { rawToken } = await createSession(db, globalViewerUserId)
    const res = await app.inject({
      method: 'GET',
      url: `/test/warehouses/${warehouseBPublicId}/probe`,
      headers: { cookie: `${SESSION_COOKIE_NAME}=${rawToken}` },
    })
    assert.equal(res.statusCode, 200)
    assert.deepEqual(res.json(), { ok: true, actorFromTx: globalViewerUserId })
  })

  it('enforces warehouse scope: 200 for warehouse A, 403 for warehouse B', async () => {
    const { rawToken } = await createSession(db, scopedOperatorUserId)

    const allowed = await app.inject({
      method: 'GET',
      url: `/test/warehouses/${warehouseAPublicId}/probe`,
      headers: { cookie: `${SESSION_COOKIE_NAME}=${rawToken}` },
    })
    assert.equal(allowed.statusCode, 200)

    const denied = await app.inject({
      method: 'GET',
      url: `/test/warehouses/${warehouseBPublicId}/probe`,
      headers: { cookie: `${SESSION_COOKIE_NAME}=${rawToken}` },
    })
    assert.equal(denied.statusCode, 403)
  })

  it('returns 403 for authenticated user without required permission', async () => {
    const { rawToken } = await createSession(db, activeUserId)
    const res = await app.inject({
      method: 'GET',
      url: `/test/warehouses/${warehouseAPublicId}/probe`,
      headers: { cookie: `${SESSION_COOKIE_NAME}=${rawToken}` },
    })
    assert.equal(res.statusCode, 403)
  })
})
