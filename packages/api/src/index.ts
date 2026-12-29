import { buildApp } from './app.js'
import { loadEnv } from './config/env.js'

const env = loadEnv()
const app = await buildApp({ env })

const closeSignals: NodeJS.Signals[] = ['SIGINT', 'SIGTERM']
for (const signal of closeSignals) {
  process.once(signal, async () => {
    app.log.info({ signal }, 'shutting down api server')
    await app.close()
    process.exit(0)
  })
}

try {
  await app.listen({ host: env.HOST, port: env.API_PORT })
} catch (err) {
  app.log.error(err)
  process.exit(1)
}
