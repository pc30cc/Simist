import type { NextConfig } from 'next'

// The browser talks to one origin. In production the reverse proxy (Caddy) sends /v1 and /health to the API.
// For local runs without the proxy, API_PROXY_URL (read at build time) adds a rewrite to the API.
const apiProxy = process.env.API_PROXY_URL

const config: NextConfig = {
  output: 'standalone',
  poweredByHeader: false,
  reactStrictMode: true,
  images: { unoptimized: true },
  async rewrites() {
    return apiProxy ? [{ source: '/v1/:path*', destination: `${apiProxy}/v1/:path*` }] : []
  },
  async headers() {
    return [
      {
        source: '/:path*',
        headers: [
          { key: 'X-Content-Type-Options', value: 'nosniff' },
          { key: 'Referrer-Policy', value: 'no-referrer' },
          { key: 'X-Frame-Options', value: 'DENY' },
          { key: 'Permissions-Policy', value: 'camera=(), microphone=(), geolocation=(), payment=(), usb=()' },
          { key: 'Cross-Origin-Opener-Policy', value: 'same-origin' },
        ],
      },
    ]
  },
}

export default config
