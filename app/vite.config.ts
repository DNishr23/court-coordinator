import react from '@vitejs/plugin-react'
import { defineConfig } from 'vite'

// https://vite.dev/config/
export default defineConfig({
  plugins: [react()],
  build: {
    // The 3D view (three.js, ~575 kB) is its own file, downloaded only when someone
    // switches 3D on, so it doesn't slow the app down. This stops the size warning for it.
    chunkSizeWarningLimit: 700,
  },
})
