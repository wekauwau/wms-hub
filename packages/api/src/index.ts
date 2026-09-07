import Fastify from 'fastify'

const server = Fastify({ logger: true })

server.get('/health', async () => {
  return { status: 'ok' }
})

const port = Number(process.env['API_PORT']) || 3000

try {
  await server.listen({ port, host: '0.0.0.0' })
} catch (err) {
  server.log.error(err)
  process.exit(1)
}
