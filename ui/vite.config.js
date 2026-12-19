import react from '@vitejs/plugin-react'
import { defineConfig } from 'vite'

// The admin UI is served by Coronet at /_/ and embedded into the binary at build time.
// The build goes into src/coronet/ui_dist, which is committed (like PocketBase's ui/dist),
// so the package ships with the dashboard and library users need no extra steps.
export default defineConfig({
  base: './',
  plugins: [react()],
  build: {
    outDir: '../src/coronet/ui_dist',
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
