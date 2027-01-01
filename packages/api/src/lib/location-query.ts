import { sql } from 'kysely'
import type { DbClient } from '../db/client.js'
import type { LocationType } from '../db/types.js'
import { toLocationDto, type LocationDto } from './dto.js'

export interface LocationListFilter {
  warehousePublicId?: string
  parentPublicId?: string
  type?: LocationType
  includeInactive?: boolean
  subtreeOfPublicId?: string
}

export async function listLocations(
  db: DbClient,
  filter: LocationListFilter,
): Promise<LocationDto[]> {
  let query = db
    .selectFrom('locations as l')
    .leftJoin('locations as w', 'w.id', 'l.warehouse_id')
    .select([
      'l.public_id',
      'l.code',
      'l.path',
      'l.type',
      'l.purpose',
      'l.is_active',
      'w.public_id as warehouse_public_id',
    ])

  if (filter.warehousePublicId) {
    query = query.where((eb) =>
      eb.exists(
        eb
          .selectFrom('locations as wh')
          .select('wh.id')
          .where('wh.public_id', '=', filter.warehousePublicId!)
          .where('wh.type', '=', 'warehouse')
          .where((wEb) =>
            wEb.or([
              wEb('l.warehouse_id', '=', wEb.ref('wh.id')),
              wEb('l.id', '=', wEb.ref('wh.id')),
            ]),
          ),
      ),
    )
  }

  if (filter.parentPublicId) {
    query = query.where((eb) =>
      eb.exists(
        eb
          .selectFrom('locations as p')
          .select('p.id')
          .where('p.public_id', '=', filter.parentPublicId!)
          .whereRef('l.parent_id', '=', 'p.id'),
      ),
    )
  }

  if (filter.subtreeOfPublicId) {
    query = query.where(
      sql<boolean>`l.path <@ (SELECT path FROM public.locations WHERE public_id = ${filter.subtreeOfPublicId}::uuid)`,
    )
  }

  if (filter.type) {
    query = query.where('l.type', '=', filter.type)
  }

  if (!filter.includeInactive) {
    query = query.where('l.is_active', '=', true)
  }

  const rows = await query.orderBy('l.path', 'asc').execute()
  return rows.map(toLocationDto)
}

export async function hasSubtreeHistoryOrReferences(
  db: DbClient,
  rootPath: string,
): Promise<boolean> {
  const res = await sql<{ has_refs: boolean }>`
    WITH target_ids AS (
      SELECT id FROM public.locations WHERE path <@ ${rootPath}::ltree
    )
    SELECT (
      EXISTS (SELECT 1 FROM ledger.stock_movements m, target_ids t WHERE m.from_location_id = t.id OR m.to_location_id = t.id)
      OR EXISTS (SELECT 1 FROM public.stock_balances sb, target_ids t WHERE sb.location_id = t.id)
      OR EXISTS (SELECT 1 FROM public.handling_units hu, target_ids t WHERE hu.location_id = t.id)
      OR EXISTS (SELECT 1 FROM public.item_serials s, target_ids t WHERE s.location_id = t.id)
      OR EXISTS (SELECT 1 FROM public.user_roles ur, target_ids t WHERE ur.warehouse_id = t.id)
    ) AS has_refs
  `.execute(db)

  return Boolean(res.rows[0]?.has_refs)
}
