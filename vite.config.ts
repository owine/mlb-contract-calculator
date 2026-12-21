/// <reference types="vitest/config" />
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
      },
      test: {
        coverage: {
          provider: 'v8' as const,
          include: ['utils/**'],
          exclude: ['**/__tests__/**'],
          // Measured coverage minus 2, rounded down. The engine has its own floor, so
          // well-covered UI helpers can't hide a drop in it.
          thresholds: {
            statements: 97,
            branches: 95,
            functions: 97,
            lines: 97,
            'utils/cbt/**': { statements: 98, branches: 97, functions: 98, lines: 98 },
          },
        },
      },
    };
});
