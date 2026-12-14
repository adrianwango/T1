import react from '@vitejs/plugin-react';
import path from 'node:path';
import { defineConfig } from 'vite';
import { nodePolyfills } from 'vite-plugin-node-polyfills';

export default defineConfig({
  plugins: [react(), nodePolyfills({ include: ['buffer'], globals: { Buffer: true } })],
  resolve: {
    alias: {
      '@': path.resolve(__dirname, 'src'),
      '@flowcap/sdk': path.resolve(__dirname, 'sdk/src/index.ts'),
    },
  },
  server: {
    host: '0.0.0.0',
    port: 5173,
    allowedHosts: true,
    // The preview only exposes this port, so the dashboard reaches the gateway through the proxy.
    proxy: {
      '/gateway': {
        target: `http://localhost:${process.env.GATEWAY_PORT ?? 3001}`,
        changeOrigin: true,
        rewrite: (p) => p.replace(/^\/gateway/, ''),
      },
    },
  },
});
