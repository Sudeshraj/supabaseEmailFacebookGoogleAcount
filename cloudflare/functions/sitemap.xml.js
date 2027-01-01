import { rpc, esc, salonPath, siteUrl } from './_shared/site.js';

export async function onRequestGet({ env }) {
  const base = siteUrl(env);
  const urls = [['/', 1.0], ['/salons', 0.8], ['/services', 0.7], ['/about', 0.4], ['/contact', 0.4],
    ['/privacy', 0.3], ['/terms', 0.3]]
    .map(([p, pr]) => `<url><loc>${base}${p}</loc><priority>${pr}</priority></url>`);
  try {
    // 1000 per call; a sitemap may hold up to 50,000 URLs
    for (let offset = 0; offset < 40000; offset += 1000) {
      const rows = await rpc(env, 'list_public_salons', { p_limit: 1000, p_offset: offset });
      for (const s of rows) {
        urls.push(`<url><loc>${esc(base + salonPath(s))}</loc>${
          s.updated_at ? `<lastmod>${s.updated_at.slice(0, 10)}</lastmod>` : ''}</url>`);
      }
      if (rows.length < 1000) break;
    }
  } catch (e) {
    console.error(e);
    return new Response('Temporarily unavailable', { status: 503 });
  }
  return new Response(
    `<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n${urls.join('\n')}\n</urlset>`,
    { headers: { 'content-type': 'application/xml; charset=utf-8', 'cache-control': 'public, max-age=3600' } });
}