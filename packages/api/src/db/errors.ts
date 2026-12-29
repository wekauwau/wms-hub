import pg from 'pg'

export interface MappedHttpError {
  statusCode: number
  code: string
  message: string
}

const UNIQUE_CONSTRAINT_MAP: Record<string, MappedHttpError> = {
  ux_stock_movements_idempotency_key: {
    statusCode: 409,
    code: 'DUPLICATE_IDEMPOTENCY_KEY',
    message: 'A stock movement with this idempotency key already exists.',
  },
}

const CHECK_CONSTRAINT_MAP: Record<string, MappedHttpError> = {
  ck_qty_non_negative: {
    statusCode: 422,
    code: 'NEGATIVE_STOCK',
    message: 'Quantity cannot be negative.',
  },
}

export function mapPostgresError(err: unknown): MappedHttpError | null {
  if (!(err instanceof pg.DatabaseError)) {
    return null
  }

  if (err.code === '23505') {
    if (err.constraint && UNIQUE_CONSTRAINT_MAP[err.constraint]) {
      return UNIQUE_CONSTRAINT_MAP[err.constraint]
    }
    return {
      statusCode: 409,
      code: 'CONFLICT',
      message: 'Resource already exists or violates a unique constraint.',
    }
  }

  if (err.code === '23503') {
    return {
      statusCode: 409,
      code: 'FOREIGN_KEY_VIOLATION',
      message: 'Referenced record does not exist or is still in use.',
    }
  }

  if (err.code === '23514') {
    if (err.constraint && CHECK_CONSTRAINT_MAP[err.constraint]) {
      return CHECK_CONSTRAINT_MAP[err.constraint]
    }
    return {
      statusCode: 422,
      code: 'CONSTRAINT_VIOLATION',
      message: err.message,
    }
  }

  if (err.code === '23502') {
    return {
      statusCode: 400,
      code: 'MISSING_REQUIRED_FIELD',
      message: `Missing required field${err.column ? `: ${err.column}` : ''}.`,
    }
  }

  if (err.code === '42501') {
    return {
      statusCode: 403,
      code: 'FORBIDDEN',
      message: 'Operation not permitted by database policy.',
    }
  }

  if (err.code === 'P0001') {
    return {
      statusCode: 422,
      code: 'BUSINESS_RULE_VIOLATION',
      message: err.message,
    }
  }

  return null
}
