import type { DbClient } from '../db/client.js'
import {
  type ScanMatch,
  toHandlingUnitDto,
  toItemDto,
  toLocationDto,
  toLotDto,
  toSerialDto,
} from './dto.js'

export type ScanKind = 'item' | 'location' | 'handling_unit' | 'lot' | 'serial'

export interface ScanQueryInput {
  q: string
  kind?: ScanKind
  warehousePublicId?: string
}

export async function resolveScanMatches(
  db: DbClient,
  input: ScanQueryInput,
): Promise<ScanMatch[]> {
  const raw = input.q.trim()
  const upper = raw.toUpperCase()
  const matches: ScanMatch[] = []

  let warehouseId: string | null = null
  if (input.warehousePublicId) {
    const wh = await db
      .selectFrom('locations')
      .select(['id'])
      .where('public_id', '=', input.warehousePublicId)
      .where('type', '=', 'warehouse')
      .executeTakeFirst()

    if (!wh) {
      return []
    }
    warehouseId = String(wh.id)
  }

  const shouldRun = (kind: ScanKind) => !input.kind || input.kind === kind

  if (shouldRun('item')) {
    const rows = await db
      .selectFrom('items as i')
      .innerJoin('uoms as u', 'u.id', 'i.base_uom_id')
      .select([
        'i.public_id',
        'i.sku',
        'i.name',
        'i.tracking_mode',
        'i.is_active',
        'u.code as base_uom_code',
      ])
      .where((eb) => eb.or([eb('i.sku', '=', raw), eb('i.sku', '=', upper)]))
      .execute()

    for (const row of rows) {
      matches.push({ kind: 'item', data: toItemDto(row) })
    }
  }

  if (shouldRun('location')) {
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
      .where((eb) =>
        eb.or([eb('l.path', '=', raw), eb('l.code', '=', raw), eb('l.code', '=', upper)]),
      )

    if (warehouseId) {
      query = query.where((eb) =>
        eb.or([eb('l.warehouse_id', '=', warehouseId), eb('l.id', '=', warehouseId)]),
      )
    }

    const rows = await query.execute()
    for (const row of rows) {
      matches.push({ kind: 'location', data: toLocationDto(row) })
    }
  }

  if (shouldRun('handling_unit')) {
    let query = db
      .selectFrom('handling_units as hu')
      .innerJoin('locations as w', 'w.id', 'hu.warehouse_id')
      .leftJoin('locations as loc', 'loc.id', 'hu.location_id')
      .select([
        'hu.public_id',
        'hu.code',
        'hu.type',
        'hu.status',
        'w.public_id as warehouse_public_id',
        'loc.public_id as location_public_id',
      ])
      .where((eb) => eb.or([eb('hu.code', '=', raw), eb('hu.code', '=', upper)]))

    if (warehouseId) {
      query = query.where('hu.warehouse_id', '=', warehouseId)
    }

    const rows = await query.execute()
    for (const row of rows) {
      matches.push({ kind: 'handling_unit', data: toHandlingUnitDto(row) })
    }
  }

  if (shouldRun('lot')) {
    const rows = await db
      .selectFrom('lots as lot')
      .innerJoin('items as i', 'i.id', 'lot.item_id')
      .select([
        'lot.public_id',
        'lot.lot_code',
        'lot.manufactured_at',
        'lot.expires_at',
        'i.public_id as item_public_id',
      ])
      .where((eb) => eb.or([eb('lot.lot_code', '=', raw), eb('lot.lot_code', '=', upper)]))
      .execute()

    for (const row of rows) {
      matches.push({ kind: 'lot', data: toLotDto(row) })
    }
  }

  if (shouldRun('serial')) {
    let query = db
      .selectFrom('item_serials as s')
      .innerJoin('items as i', 'i.id', 's.item_id')
      .leftJoin('lots as lot', 'lot.id', 's.lot_id')
      .leftJoin('locations as w', 'w.id', 's.warehouse_id')
      .leftJoin('locations as loc', 'loc.id', 's.location_id')
      .leftJoin('handling_units as hu', 'hu.id', 's.handling_unit_id')
      .select([
        's.public_id',
        's.serial_no',
        's.status',
        'i.public_id as item_public_id',
        'i.sku as item_sku',
        'lot.lot_code',
        'w.public_id as warehouse_public_id',
        'loc.public_id as location_public_id',
        'hu.public_id as handling_unit_public_id',
      ])
      .where((eb) => eb.or([eb('s.serial_no', '=', raw), eb('s.serial_no', '=', upper)]))

    if (warehouseId) {
      query = query.where('s.warehouse_id', '=', warehouseId)
    }

    const rows = await query.execute()
    for (const row of rows) {
      matches.push({ kind: 'serial', data: toSerialDto(row) })
    }
  }

  return matches
}
