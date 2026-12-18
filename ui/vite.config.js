import react from '@vitejs/plugin-react'
import { defineConfig } from 'vite'

// The admin UI is served by NimBase at /_/ and embedded into the binary at build time.
export default defineConfig({
  base: './',
  plugins: [react()],
  build: {
    outDir: 'dist',
    emptyOutDir: true,
    chunkSizeWarningLimit: 2000,
  },
  server: {
    port: 5173,
    proxy: {
      '/api': 'http://127.0.0.1:8090',
    },
  },
})
