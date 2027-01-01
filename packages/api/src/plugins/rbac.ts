import type { FastifyReply, FastifyRequest } from 'fastify'
import { sql } from 'kysely'
import { z } from 'zod'
import type { DbClient } from '../db/client.js'

const uuidSchema = z.uuid()

export interface RequirePermissionOptions {
  /** Static warehouse public_id (UUID) for warehouse-scoped checks. */
  warehousePublicId?: string
  /** Optional extractor for a request-derived warehouse public_id (params/query/body). */
  getWarehousePublicId?: (request: FastifyRequest) => string | undefined
  /**
   * When true, checks if the user has the permission globally OR for at least one
   * warehouse in their active grants (useful for list endpoints before scoping).
   */
  allowAnyWarehouse?: boolean
}

export function createRequirePermission(db: DbClient) {
  return function requirePermission(permissionCode: string, opts: RequirePermissionOptions = {}) {
    return async function rbacGuard(request: FastifyRequest, reply: FastifyReply) {
      const auth = request.auth
      if (!auth) {
        return reply.status(401).send({
          error: 'UNAUTHORIZED',
          message: 'Authentication required.',
        })
      }

      const rawWarehousePublicId = opts.warehousePublicId ?? opts.getWarehousePublicId?.(request)

      let warehousePublicId: string | null = null
      if (rawWarehousePublicId !== undefined) {
        const parsed = uuidSchema.safeParse(rawWarehousePublicId)
        if (!parsed.success) {
          return reply.status(400).send({
            error: 'VALIDATION_ERROR',
            message: 'Invalid warehouse identifier.',
          })
        }
        warehousePublicId = parsed.data
      }

      if (opts.allowAnyWarehouse && warehousePublicId === null) {
        const hasAny = await sql<{ allowed: boolean }>`
          SELECT EXISTS (
            SELECT 1
            FROM public.users AS u
            INNER JOIN public.user_roles AS ur ON ur.user_id = u.id
            INNER JOIN public.role_permissions AS rp ON rp.role_id = ur.role_id
            INNER JOIN public.permissions AS p ON p.id = rp.permission_id
            WHERE u.id = ${auth.actorId}::bigint
              AND u.is_active
              AND u.deleted_at IS NULL
              AND p.code = ${permissionCode}
          ) AS allowed
        `.execute(db)

        if (!hasAny.rows[0]?.allowed) {
          return reply.status(403).send({
            error: 'FORBIDDEN',
            message: 'Insufficient permissions.',
          })
        }
        return
      }

      const result = await sql<{ allowed: boolean }>`
        SELECT public.user_has_permission(
          ${auth.actorId}::bigint,
          ${permissionCode},
          (
            SELECT l.id
            FROM public.locations AS l
            WHERE ${warehousePublicId}::uuid IS NOT NULL
              AND l.public_id = ${warehousePublicId}::uuid
              AND l.type = 'warehouse'::public.location_type
              AND l.is_active
          )
        ) AS allowed
      `.execute(db)

      if (!result.rows[0]?.allowed) {
        return reply.status(403).send({
          error: 'FORBIDDEN',
          message: 'Insufficient permissions for this scope.',
        })
      }
    }
  }
}
