import type { HandlingUnitType, LocationType } from '../db/types.js'

export interface LocationDto {
  publicId: string
  warehousePublicId: string | null
  code: string
  path: string
  type: LocationType
  purpose: string | null
  isActive: boolean
}

export interface ItemDto {
  publicId: string
  sku: string
  name: string
  baseUomCode: string
  trackingMode: string
  isActive: boolean
}

export interface HandlingUnitDto {
  publicId: string
  warehousePublicId: string
  locationPublicId: string | null
  code: string
  type: HandlingUnitType
  status: string
}

export interface LotDto {
  publicId: string
  itemPublicId: string
  lotCode: string
  manufacturedAt: string | null
  expiresAt: string | null
}

export interface SerialDto {
  publicId: string
  itemPublicId: string
  itemSku: string
  lotCode: string | null
  warehousePublicId: string | null
  locationPublicId: string | null
  handlingUnitPublicId: string | null
  serialNo: string
  status: string
}

export type ScanMatch =
  | { kind: 'item'; data: ItemDto }
  | { kind: 'location'; data: LocationDto }
  | { kind: 'handling_unit'; data: HandlingUnitDto }
  | { kind: 'lot'; data: LotDto }
  | { kind: 'serial'; data: SerialDto }

function toIsoString(value: Date | string | null): string | null {
  if (value === null) return null
  return value instanceof Date ? value.toISOString() : value
}

export function toLocationDto(row: {
  public_id: string
  warehouse_public_id: string | null
  code: string
  path: string
  type: LocationType
  purpose: string | null
  is_active: boolean
}): LocationDto {
  return {
    publicId: row.public_id,
    warehousePublicId: row.warehouse_public_id,
    code: row.code,
    path: row.path,
    type: row.type,
    purpose: row.purpose,
    isActive: row.is_active,
  }
}

export function toItemDto(row: {
  public_id: string
  sku: string
  name: string
  base_uom_code: string
  tracking_mode: string
  is_active: boolean
}): ItemDto {
  return {
    publicId: row.public_id,
    sku: row.sku,
    name: row.name,
    baseUomCode: row.base_uom_code,
    trackingMode: row.tracking_mode,
    isActive: row.is_active,
  }
}

export function toHandlingUnitDto(row: {
  public_id: string
  warehouse_public_id: string
  location_public_id: string | null
  code: string
  type: HandlingUnitType
  status: string
}): HandlingUnitDto {
  return {
    publicId: row.public_id,
    warehousePublicId: row.warehouse_public_id,
    locationPublicId: row.location_public_id,
    code: row.code,
    type: row.type,
    status: row.status,
  }
}

export function toLotDto(row: {
  public_id: string
  item_public_id: string
  lot_code: string
  manufactured_at: Date | string | null
  expires_at: Date | string | null
}): LotDto {
  return {
    publicId: row.public_id,
    itemPublicId: row.item_public_id,
    lotCode: row.lot_code,
    manufacturedAt: toIsoString(row.manufactured_at),
    expiresAt: toIsoString(row.expires_at),
  }
}

export function toSerialDto(row: {
  public_id: string
  item_public_id: string
  item_sku: string
  lot_code: string | null
  warehouse_public_id: string | null
  location_public_id: string | null
  handling_unit_public_id: string | null
  serial_no: string
  status: string
}): SerialDto {
  return {
    publicId: row.public_id,
    itemPublicId: row.item_public_id,
    itemSku: row.item_sku,
    lotCode: row.lot_code,
    warehousePublicId: row.warehouse_public_id,
    locationPublicId: row.location_public_id,
    handlingUnitPublicId: row.handling_unit_public_id,
    serialNo: row.serial_no,
    status: row.status,
  }
}
