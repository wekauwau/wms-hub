export interface AuthContext {
  userPublicId: string
  actorId: string
  sessionId: string
  roles: string[]
  warehousePublicIds: string[]
}

declare module 'fastify' {
  interface FastifyRequest {
    auth?: AuthContext
  }
}
