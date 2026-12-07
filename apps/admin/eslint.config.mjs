import next from 'eslint-config-next/core-web-vitals'
import nextTs from 'eslint-config-next/typescript'

const config = [
  ...next,
  ...nextTs,
  { ignores: ['.next/**', 'node_modules/**', 'e2e-results/**', 'playwright-report/**', 'next-env.d.ts'] },
  {
    rules: {
      'react/no-danger': 'error',
      'no-restricted-syntax': [
        'error',
        { selector: "JSXAttribute[name.name='dangerouslySetInnerHTML']", message: 'No raw HTML.' },
        { selector: "JSXAttribute[name.name='style']", message: 'Use classes: the CSP allows no inline styles.' },
      ],
    },
  },
]

export default config
