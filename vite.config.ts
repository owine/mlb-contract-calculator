import path from 'path';
import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';
import tailwindcss from '@tailwindcss/vite';
// Builds the app as a Cloudflare Worker (static assets only): `vite build`
// writes Cloudflare's Build Output to .cloudflare/output/, which `cf deploy`
// uploads, and `vite preview` serves it in the Workers runtime. Worker settings
// live in cloudflare.config.ts. The plugin is skipped under Vitest: the tests are
// pure functions and don't need the Workers runtime.
import { cloudflare } from '@cloudflare/vite-plugin';

export default defineConfig(() => {
    return {
      server: {
        port: 3000,
        host: '0.0.0.0',
      },
      plugins: [tailwindcss(), react(), ...(process.env.VITEST ? [] : [cloudflare()])],
      resolve: {
        alias: {
          '@': path.resolve(import.meta.dirname, '.'),
        }
      }
    };
});
