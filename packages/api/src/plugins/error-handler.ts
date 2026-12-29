import type { FastifyInstance } from 'fastify'
import { z, ZodError } from 'zod'
import { mapPostgresError } from '../db/errors.js'

export function registerErrorHandler(app: FastifyInstance) {
  app.setErrorHandler((error, _request, reply) => {
    if (error instanceof ZodError) {
      return reply.status(400).send({
        error: 'VALIDATION_ERROR',
        message: 'Invalid request payload.',
        details: z.flattenError(error),
      })
    }

    const pgError = mapPostgresError(error)
    if (pgError) {
      return reply.status(pgError.statusCode).send({
        error: pgError.code,
        message: pgError.message,
      })
    }

    app.log.error(error)
    const statusCode =
      typeof (error as { statusCode?: unknown }).statusCode === 'number' &&
      (error as { statusCode: number }).statusCode >= 400
        ? (error as { statusCode: number }).statusCode
        : 500

    return reply.status(statusCode).send({
      error: statusCode >= 500 ? 'INTERNAL_SERVER_ERROR' : 'REQUEST_ERROR',
      message: statusCode >= 500 ? 'An unexpected error occurred.' : (error as Error).message,
    })
  })
}
