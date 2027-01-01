// Shared helpers. No onRequest export, so this file is not a public route.
export const siteUrl = (env) => env.SITE_URL || 'https://www.beautibooker.com';

export async function rpc(env, name, body) {
  const key = env.SUPABASE_ANON_KEY;
  const headers = { apikey: key, 'content-type': 'application/json' };
  // legacy anon keys are JWTs; new "sb_publishable_" keys must not be sent as Bearer
  if (key.startsWith('eyJ')) headers.authorization = `Bearer ${key}`;
  const res = await fetch(`${env.SUPABASE_URL}/rest/v1/rpc/${name}`, {
    method: 'POST', headers, body: JSON.stringify(body),
  });
  if (!res.ok) throw new Error(`${name}: ${res.status} ${await res.text()}`);
  return res.json();
}

export const esc = (v) => String(v ?? '').replace(/[&<>"']/g,
  (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);

// \p{M} keeps Sinhala / Tamil vowel signs
export const slugify = (name) => String(name ?? '').toLowerCase()
  .replace(/[^\p{L}\p{M}\p{N}\u200d]+/gu, '-').replace(/^-+|-+$/g, '').slice(0, 80);

export const salonPath = (s) => `/s/${s.id}-${encodeURIComponent(slugify(s.name))}`;

export const httpsUrl = (u) => (/^https:\/\//i.test(u || '') ? u : null);

export function page(env, { title, description, ogTitle, ogDescription, canonical, image, jsonLd, body, status = 200, noindex = false, loginUrl }) {
  const ads = noindex ? null : env.ADSENSE_CLIENT; // no ads on thin / error pages // e.g. ca-pub-1234567890123456
  const html = `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${esc(title)}</title>
<meta name="description" content="${esc(description)}">
${noindex ? '<meta name="robots" content="noindex">' : ''}
${canonical ? `<link rel="canonical" href="${esc(canonical)}">
<meta property="og:url" content="${esc(canonical)}">` : ''}
<meta property="og:type" content="website">
<meta property="og:site_name" content="Beautibooker">
<meta property="og:title" content="${esc(ogTitle || title)}">
<meta property="og:description" content="${esc(ogDescription || description)}">
<meta property="og:image" content="${esc(image || siteUrl(env) + '/images/og-image.jpg')}">
<meta property="og:image:alt" content="${esc(ogTitle || title)}">
${image ? '' : '<meta property="og:image:width" content="1200">\n<meta property="og:image:height" content="630">'}
<meta name="twitter:card" content="summary_large_image">
<link rel="icon" href="/favicon.png">
${ads ? `<meta name="google-adsense-account" content="${esc(ads)}">
<script async src="https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js?client=${esc(ads)}" crossorigin="anonymous"></script>` : ''}
${jsonLd ? `<script type="application/ld+json">${JSON.stringify(jsonLd).replace(/</g, '\\u003c')}</script>` : ''}
<style>
:root{color-scheme:light dark;--pink:#FF6B8B;--bg:#f7f7f9;--card:#fff;--text:#1f1f24;--muted:#6b6b75;--line:#e6e6ea}
@media (prefers-color-scheme:dark){:root{--bg:#121212;--card:#1e1e1e;--text:#f2f2f2;--muted:#a8a8b0;--line:#333}}
*{box-sizing:border-box}
body{margin:0;font-family:Roboto,system-ui,sans-serif;line-height:1.5;background:var(--bg);color:var(--text);overflow-wrap:anywhere}
.wrap{max-width:1000px;margin:auto;padding:0 16px 40px}
nav{display:flex;justify-content:space-between;padding:14px 0}
nav a,footer a{margin-right:14px;color:inherit;text-decoration:none}
h1{font-size:26px;margin:0}
h2{font-size:21px;margin:28px 0 12px}
.cover{display:block;width:calc(100% + 32px);margin:0 -16px;height:280px;object-fit:cover;background:linear-gradient(135deg,#ff9a9e,var(--pink))}
.head{display:flex;justify-content:space-between;align-items:flex-start;gap:8px;min-height:64px}
.logo{width:96px;height:96px;flex:none;margin-top:-40px;position:relative;border-radius:50%;border:4px solid var(--card);background:var(--card);object-fit:cover;display:flex;align-items:center;justify-content:center;font-size:36px;color:var(--pink)}
.actions{display:flex;gap:8px;padding-top:10px}
.round{width:44px;height:44px;border:0;border-radius:50%;background:var(--pink);color:#fff;font-size:20px;display:flex;align-items:center;justify-content:center;text-decoration:none;cursor:pointer}
.vip{background:#ffa000}
.card{background:var(--card);border:1px solid var(--line);border-radius:16px;padding:16px;margin:12px 0}
.muted,small{color:var(--muted)}
.stars{color:#ffb300}
.pill{display:inline-block;border-radius:20px;padding:2px 12px;font-size:13px;margin-left:8px}
.open{color:#2e9d46;background:#2e9d4622}.closed{color:#e53935;background:#e5393522}
.category{background:#ff6b8b14;border:1px solid #ff6b8b38;border-radius:14px;padding:12px 10px;margin-top:12px}
.category h3{font-family:Georgia,serif;font-style:italic;text-align:center;color:var(--pink);margin:0 0 12px;padding-bottom:6px;border-bottom:1px solid var(--pink)}
.category h4{font-size:13px;text-transform:uppercase;letter-spacing:1.3px;margin:12px 0 4px}
.row{display:flex;align-items:center;gap:10px;border:1px solid var(--line);border-radius:10px;padding:8px;margin:6px 0 0 14px}
.grow{flex:1;min-width:0}
.btn{display:block;text-align:center;background:var(--pink);color:#fff;padding:13px;border-radius:30px;text-decoration:none;font-weight:600;margin:16px 0}
.show{display:inline-block;flex:none;border:1px solid var(--pink);color:var(--pink);border-radius:20px;padding:2px 14px;text-decoration:none;margin:2px 4px 2px 0}
.offer{border-color:#ff980066}
footer{margin-top:40px;font-size:14px;opacity:.7}
@media (min-width:801px){.cover{width:100%;margin:0;height:350px}}
</style>
</head>
<body><div class="wrap">
<nav><a href="/salons"><b>Beautibooker</b></a>${loginUrl ? `<a data-app href="${esc(loginUrl)}" rel="nofollow">Log in</a>` : '<a href="/login">Log in</a>'}</nav>
${body}
<footer><a href="/about">About</a><a href="/contact">Contact</a><a href="/privacy">Privacy</a><a href="/terms">Terms</a></footer>
</div></body></html>`;
  return new Response(html, {
    status,
    headers: {
      'content-type': 'text/html; charset=utf-8',
      'cache-control': status === 200 ? 'public, max-age=300' : 'no-store',
    },
  });
}

export const errorPage = (env, status, message) => page(env, {
  title: `${message} | Beautibooker`, description: message, status, noindex: true,
  body: `<h1>${esc(message)}</h1><p><a href="/salons">Browse businesses</a></p>`,
});