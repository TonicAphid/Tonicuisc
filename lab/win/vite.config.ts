import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';

// Tauri 会通过 devUrl 连这个端口，端口被占用时直接失败，别悄悄换一个。
export default defineConfig({
  plugins: [react()],
  clearScreen: false,
  server: {
    port: 1420,
    strictPort: true,
    host: 'localhost',
  },
});
