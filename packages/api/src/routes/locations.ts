import type { FastifyPluginAsync } from 'fastify'
import { sql } from 'kysely'
import { z } from 'zod'
import { withActorTx, type DbClient } from '../db/client.js'
import { hasSubtreeHistoryOrReferences, listLocations } from '../lib/location-query.js'
import { createRequirePermission } from '../plugins/rbac.js'

export interface LocationsRoutesOptions {
  db: DbClient
}

const locationTypeSchema = z.enum([
  'aisle',
  'bin',
  'dock',
  'quarantine',
  'rack',
  'staging',
  'warehouse',
  'zone',
])

const locationCodeSchema = z
  .string()
  .trim()
  .transform((v) => v.toUpperCase())
  .pipe(z.string().regex(/^[A-Z0-9_]+$/))

const listQuerySchema = z.object({
  warehousePublicId: z.uuid().optional(),
  parentPublicId: z.uuid().optional(),
  subtreeOfPublicId: z.uuid().optional(),
  type: locationTypeSchema.optional(),
  includeInactive: z.coerce.boolean().optional(),
})

const createLocationSchema = z.object({
  parentPublicId: z.uuid().nullable().optional(),
  code: locationCodeSchema,
  type: locationTypeSchema,
  purpose: z.string().trim().min(1).max(64).nullable().optional(),
  capacity: z
    .string()
    .regex(/^\d+(\.\d{1,4})?$/)
    .nullable()
    .optional(),
  uomCode: z.string().trim().min(1).max(32).nullable().optional(),
  address: z.string().trim().min(1).max(255).nullable().optional(),
  description: z.string().trim().max(500).nullable().optional(),
})

const updateLocationSchema = z.object({
  parentPublicId: z.uuid().nullable().optional(),
  code: locationCodeSchema.optional(),
  purpose: z.string().trim().min(1).max(64).nullable().optional(),
  capacity: z
    .string()
    .regex(/^\d+(\.\d{1,4})?$/)
    .nullable()
    .optional(),
  uomCode: z.string().trim().min(1).max(32).nullable().optional(),
  address: z.string().trim().min(1).max(255).nullable().optional(),
  description: z.string().trim().max(500).nullable().optional(),
  isActive: z.boolean().optional(),
})

const paramsSchema = z.object({
  publicId: z.uuid(),
})

export const locationsRoutes: FastifyPluginAsync<LocationsRoutesOptions> = async (
  fastify,
  opts,
) => {
  const requirePermission = createRequirePermission(opts.db)

  fastify.get(
    '/locations',
    {
      preHandler: [
        requirePermission('locations.read', {
          getWarehousePublicId: (req) => {
            const q = req.query as { warehousePublicId?: unknown }
            return typeof q.warehousePublicId === 'string' ? q.warehousePublicId : undefined
          },
          allowAnyWarehouse: true,
        }),
      ],
    },
    async (request, reply) => {
      const parsed = listQuerySchema.safeParse(request.query)
      if (!parsed.success) {
        return reply.code(400).send({
          code: 'INVALID_QUERY',
          message: 'Invalid locations query parameters.',
          issues: z.flattenError(parsed.error).fieldErrors,
        })
      }

      const items = await listLocations(opts.db, parsed.data)
      return { items }
    },
  )

  fastify.post(
    '/locations',
    {
      preHandler: [
        requirePermission('locations.write', {
          getWarehousePublicId: (req) => {
            const b = req.body as { parentPublicId?: unknown }
            return typeof b.parentPublicId === 'string' ? b.parentPublicId : undefined
          },
          allowAnyWarehouse: true,
        }),
      ],
    },
    async (request, reply) => {
      const auth = request.auth
      if (!auth) {
        return reply.code(401).send({ error: 'UNAUTHORIZED', message: 'Authentication required.' })
      }

      const parsed = createLocationSchema.safeParse(request.body)
      if (!parsed.success) {
        return reply.code(400).send({
          code: 'VALIDATION_ERROR',
          message: 'Invalid location payload.',
          issues: z.flattenError(parsed.error).fieldErrors,
        })
      }

      const body = parsed.data
      const created = await withActorTx(opts.db, auth.actorId, async (tx) => {
        const parentRow = body.parentPublicId
          ? await tx
              .selectFrom('locations')
              .select(['id'])
              .where('public_id', '=', body.parentPublicId)
              .executeTakeFirst()
          : null

        if (body.parentPublicId && !parentRow) {
          return { notFound: 'PARENT_NOT_FOUND' as const }
        }

        const uomRow = body.uomCode
          ? await tx
              .selectFrom('uoms')
              .select(['id'])
              .where('code', '=', body.uomCode.toUpperCase())
              .executeTakeFirst()
          : null

        if (body.uomCode && !uomRow) {
          return { notFound: 'UOM_NOT_FOUND' as const }
        }

        const row = await tx
          .insertInto('locations')
          .values({
            parent_id: parentRow ? parentRow.id : null,
            code: body.code,
            path: sql<string>`${body.code}::ltree`,
            type: body.type,
            purpose: body.purpose ?? null,
            capacity: body.capacity ?? null,
            uom_id: uomRow ? uomRow.id : null,
            address: body.address ?? null,
            description: body.description ?? null,
          })
          .returning(['public_id'])
          .executeTakeFirstOrThrow()

        return { publicId: row.public_id }
      })

      if ('notFound' in created) {
        return reply.code(404).send({
          code: created.notFound,
          message: 'Referenced entity not found.',
        })
      }

      return reply.code(201).send({ publicId: created.publicId })
    },
  )

  fastify.patch(
    '/locations/:publicId',
    {
      preHandler: [requirePermission('locations.write', { allowAnyWarehouse: true })],
    },
    async (request, reply) => {
      const auth = request.auth
      if (!auth) {
        return reply.code(401).send({ error: 'UNAUTHORIZED', message: 'Authentication required.' })
      }

      const rawBody = request.body as Record<string, unknown> | undefined
      if (rawBody && 'type' in rawBody) {
        return reply.code(422).send({
          code: 'IMMUTABLE_FIELD',
          message: 'Location type cannot be changed after creation.',
        })
      }

      const params = paramsSchema.safeParse(request.params)
      const body = updateLocationSchema.safeParse(request.body)
      if (!params.success || !body.success) {
        return reply.code(400).send({
          code: 'VALIDATION_ERROR',
          message: 'Invalid location update request.',
        })
      }

      const result = await withActorTx(opts.db, auth.actorId, async (tx) => {
        const existing = await tx
          .selectFrom('locations')
          .select(['id', 'public_id'])
          .where('public_id', '=', params.data.publicId)
          .executeTakeFirst()

        if (!existing) {
          return { status: 404 as const }
        }

        let parentIdUpdate: string | null | undefined = undefined
        if (body.data.parentPublicId !== undefined) {
          if (body.data.parentPublicId === null) {
            parentIdUpdate = null
          } else {
            const parent = await tx
              .selectFrom('locations')
              .select(['id'])
              .where('public_id', '=', body.data.parentPublicId)
              .executeTakeFirst()
            if (!parent) return { status: 404 as const, code: 'PARENT_NOT_FOUND' }
            parentIdUpdate = String(parent.id)
          }
        }

        let uomIdUpdate: string | null | undefined = undefined
        if (body.data.uomCode !== undefined) {
          if (body.data.uomCode === null) {
            uomIdUpdate = null
          } else {
            const uom = await tx
              .selectFrom('uoms')
              .select(['id'])
              .where('code', '=', body.data.uomCode.toUpperCase())
              .executeTakeFirst()
            if (!uom) return { status: 404 as const, code: 'UOM_NOT_FOUND' }
            uomIdUpdate = String(uom.id)
          }
        }

        await tx
          .updateTable('locations')
          .set({
            ...(parentIdUpdate !== undefined ? { parent_id: parentIdUpdate } : {}),
            ...(body.data.code !== undefined ? { code: body.data.code } : {}),
            ...(body.data.purpose !== undefined ? { purpose: body.data.purpose } : {}),
            ...(body.data.capacity !== undefined ? { capacity: body.data.capacity } : {}),
            ...(uomIdUpdate !== undefined ? { uom_id: uomIdUpdate } : {}),
            ...(body.data.address !== undefined ? { address: body.data.address } : {}),
            ...(body.data.description !== undefined ? { description: body.data.description } : {}),
            ...(body.data.isActive !== undefined ? { is_active: body.data.isActive } : {}),
          })
          .where('id', '=', existing.id)
          .execute()

        return { status: 200 as const, publicId: existing.public_id }
      })

      if (result.status === 404) {
        return reply.code(404).send({
          code: 'code' in result && result.code ? result.code : 'LOCATION_NOT_FOUND',
          message: 'Location not found.',
        })
      }

      return { publicId: result.publicId }
    },
  )

  fastify.delete(
    '/locations/:publicId',
    {
      preHandler: [requirePermission('locations.write', { allowAnyWarehouse: true })],
    },
    async (request, reply) => {
      const auth = request.auth
      if (!auth) {
        return reply.code(401).send({ error: 'UNAUTHORIZED', message: 'Authentication required.' })
      }

      const params = paramsSchema.safeParse(request.params)
      if (!params.success) {
        return reply.code(400).send({ code: 'VALIDATION_ERROR', message: 'Invalid location ID.' })
      }

      const outcome = await withActorTx(opts.db, auth.actorId, async (tx) => {
        const loc = await tx
          .selectFrom('locations')
          .select(['id', 'path'])
          .where('public_id', '=', params.data.publicId)
          .executeTakeFirst()

        if (!loc) {
          return { kind: 'not_found' as const }
        }

        const referenced = await hasSubtreeHistoryOrReferences(tx, loc.path)
        if (referenced) {
          return { kind: 'conflict' as const }
        }

        await tx
          .deleteFrom('locations')
          .where(sql<boolean>`path <@ ${loc.path}::ltree`)
          .execute()

        return { kind: 'deleted' as const }
      })

      if (outcome.kind === 'not_found') {
        return reply.code(404).send({ code: 'LOCATION_NOT_FOUND', message: 'Location not found.' })
      }

      if (outcome.kind === 'conflict') {
        return reply.code(409).send({
          code: 'LOCATION_IN_USE',
          message:
            'Location or subtree has history or references; deactivate with isActive=false instead.',
        })
      }

      return reply.code(204).send()
    },
  )
}
