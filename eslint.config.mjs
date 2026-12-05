// ESLint 9 flat config. next lint was removed in Next.js 16, so CI runs eslint directly.
import nextCoreWebVitals from 'eslint-config-next/core-web-vitals'

const config = [
  ...nextCoreWebVitals,
  { ignores: ['.next/**', 'prisma/generated/**', 'next-env.d.ts'] },
]

export default config
