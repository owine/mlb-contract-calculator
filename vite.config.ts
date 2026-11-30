import path from 'path';
import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';
import tailwindcss from '@tailwindcss/vite';
// Builds the app as a Cloudflare Worker (static assets only): `vite build`
// writes Cloudflare's Build Output to .cloudflare/output/, which `cf deploy`
// uploads, and `vite preview` serves it in the Workers runtime. Worker settings
// live in cloudflare.config.ts.
import { cloudflare } from '@cloudflare/vite-plugin';

export default defineConfig(() => {
    return {
      server: {
        port: 3000,
        host: '0.0.0.0',
      },
      plugins: [tailwindcss(), react(), cloudflare()],
      resolve: {
        alias: {
          '@': path.resolve(import.meta.dirname, '.'),
        }
      }
    };
});
