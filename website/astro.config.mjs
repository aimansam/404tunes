import { defineConfig } from 'astro/config';
import tailwindcss from '@tailwindcss/vite';

// Served from https://aimansam.github.io/404tunes/
export default defineConfig({
  site: 'https://aimansam.github.io',
  base: '/404tunes',
  trailingSlash: 'always',
  vite: { plugins: [tailwindcss()] },
});
