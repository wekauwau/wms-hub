import type { FastifyRequest } from 'fastify'
import { withActorTx, type DbClient, type DbTx } from './client.js'

export class MissingActorError extends Error {
  readonly statusCode = 401
  readonly code = 'UNAUTHORIZED'

  constructor(message = 'Authenticated actor context is required.') {
    super(message)
    this.name = 'MissingActorError'
  }
}

export async function runAsActor<T>(
  db: DbClient,
  request: FastifyRequest,
  fn: (trx: DbTx) => Promise<T>,
): Promise<T> {
  const actorId = request.auth?.actorId
  if (!actorId) {
    throw new MissingActorError()
  }

  return withActorTx(db, actorId, fn)
}
