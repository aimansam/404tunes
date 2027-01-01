import { defineConfig } from 'astro/config';
import tailwindcss from '@tailwindcss/vite';

// GitHub Pages with a custom domain (set in the repository's Pages settings), so the site is at the root.
export default defineConfig({
  site: 'https://404tunes.aimansam.my',
  trailingSlash: 'always',
  vite: { plugins: [tailwindcss()] },
});
