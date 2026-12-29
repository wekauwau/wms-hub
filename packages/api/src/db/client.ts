import { Kysely, PostgresDialect, sql, type Transaction } from 'kysely'
import pg from 'pg'
import type { DB } from './types.js'

export type DbClient = Kysely<DB>
export type DbTx = Transaction<DB>

export function createDb(connectionString: string, max = 10) {
  const pool = new pg.Pool({
    connectionString,
    max,
  })

  const db = new Kysely<DB>({
    dialect: new PostgresDialect({ pool }),
  })

  return { db, pool }
}

/**
 * Runs a callback inside a transaction with a transaction-local actor ID
 * so audit/ledger triggers can read `public.current_actor_id()`.
 */
export async function withActorTx<T>(
  db: DbClient,
  actorId: string | number | bigint,
  fn: (trx: DbTx) => Promise<T>,
): Promise<T> {
  return db.transaction().execute(async (trx) => {
    await sql`SELECT set_config('app.actor_id', ${String(actorId)}, true)`.execute(trx)
    return fn(trx)
  })
}
