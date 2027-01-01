import type { FastifyPluginAsync } from 'fastify'
import { z } from 'zod'
import type { DbClient } from '../db/client.js'
import { resolveScanMatches } from '../lib/scan-query.js'
import { createRequirePermission } from '../plugins/rbac.js'

export interface ScanRoutesOptions {
  db: DbClient
}

const scanQuerySchema = z.object({
  q: z.string().trim().min(1).max(128),
  kind: z.enum(['item', 'location', 'handling_unit', 'lot', 'serial']).optional(),
  warehousePublicId: z.uuid().optional(),
})

export const scanRoutes: FastifyPluginAsync<ScanRoutesOptions> = async (fastify, opts) => {
  const requirePermission = createRequirePermission(opts.db)

  fastify.get(
    '/scan',
    {
      preHandler: [
        requirePermission('stock.read', {
          getWarehousePublicId: (req) => {
            const q = req.query as { warehousePublicId?: unknown }
            return typeof q.warehousePublicId === 'string' ? q.warehousePublicId : undefined
          },
          allowAnyWarehouse: true,
        }),
      ],
    },
    async (request, reply) => {
      const parsed = scanQuerySchema.safeParse(request.query)
      if (!parsed.success) {
        return reply.code(400).send({
          code: 'INVALID_QUERY',
          message: 'Invalid scan query parameters.',
          issues: z.flattenError(parsed.error).fieldErrors,
        })
      }

      const matches = await resolveScanMatches(opts.db, parsed.data)
      if (matches.length === 0) {
        return reply.code(404).send({
          code: 'SCAN_NOT_FOUND',
          message: 'No matching entity found for scan query.',
        })
      }

      return { matches }
    },
  )
}
