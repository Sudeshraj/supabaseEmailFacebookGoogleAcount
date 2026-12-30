// Cloudflare Workers (static assets) entry point.
// Routes the public pages to the handlers in ./functions; everything else is the Flutter web app.
import { onRequestGet as salonPage } from './functions/s/[slug].js';
import { onRequestGet as salonList } from './functions/salons.js';
import { onRequestGet as sitemap } from './functions/sitemap.xml.js';

export default {
  async fetch(request, env) {
    const { pathname } = new URL(request.url);

    if (request.method === 'GET' || request.method === 'HEAD') {
      if (pathname === '/salons' || pathname === '/salons/') return salonList({ request, env });
      if (pathname === '/sitemap.xml') return sitemap({ request, env });

      const match = /^\/s\/([^/]+)\/?$/.exec(pathname);
      if (match) return salonPage({ request, env, params: { slug: match[1] } });
    }

    return env.ASSETS.fetch(request);
  },
};