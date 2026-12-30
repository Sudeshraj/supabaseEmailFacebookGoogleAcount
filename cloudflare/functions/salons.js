import { rpc, page, errorPage, esc, salonPath, httpsUrl, siteUrl } from './_shared/site.js';

const SIZE = 100;

const styles = `<style>
.grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(min(280px,100%),1fr));gap:16px;margin:20px 0}
.salon{display:flex;flex-direction:column;background:var(--card);border:1px solid var(--line);border-radius:16px;overflow:hidden;color:inherit;text-decoration:none;box-shadow:0 2px 10px #0000000d;transition:transform .15s,box-shadow .15s}
.salon:hover,.salon:focus-visible{transform:translateY(-3px);box-shadow:0 8px 22px #0000001f}
.pic{height:150px;background:linear-gradient(135deg,#ff9a9e,#FF6B8B)}
.pic img{width:100%;height:100%;object-fit:cover;display:block}
.info{display:flex;flex-direction:column;flex:1;padding:0 14px 14px}
.avatar{width:64px;height:64px;margin-top:-32px;position:relative;border-radius:50%;border:3px solid var(--card);background:var(--card);object-fit:cover;display:flex;align-items:center;justify-content:center;font-size:24px;color:#FF6B8B}
.salon h2{font-size:18px;margin:8px 0 2px}
.salon p{margin:4px 0;font-size:14px}
.chips{display:flex;flex-wrap:wrap;gap:6px;margin:8px 0}
.chips span{font-size:12px;border-radius:20px;padding:2px 10px;background:#ff6b8b14;border:1px solid #ff6b8b38}
.foot{display:flex;justify-content:space-between;align-items:center;gap:8px;margin-top:auto;padding-top:10px}
.salon{position:relative}
.main::after{content:'';position:absolute;inset:0}
.main{color:inherit;text-decoration:none}
.details{position:relative;z-index:1;font-size:13px;color:var(--muted)}
.ad{grid-column:1/-1;margin:24px 0;text-align:center;overflow:hidden}
.ad:has(ins[data-ad-status="unfilled"]){display:none}
.view{background:#FF6B8B;color:#fff;border-radius:20px;padding:6px 18px;font-weight:600;font-size:14px;margin-left:auto}
</style>`;

const card = (s) => {
  const cover = httpsUrl(s.cover_url);
  const logo = httpsUrl(s.logo_url);
  const services = (s.services || []).map((name) => `<span>${esc(name)}</span>`).join('');
  const appUrl = `/customer/salon-profile?id=${encodeURIComponent(s.id)}`;
  return `<div class="salon">
<div class="pic">${cover ? `<img src="${esc(cover)}" alt="" loading="lazy">` : ''}</div>
<div class="info">
${logo ? `<img class="avatar" src="${esc(logo)}" alt="" loading="lazy">` : '<div class="avatar" aria-hidden="true">✂</div>'}
<h2><a class="main" data-app href="${appUrl}" rel="nofollow">${esc(s.name)}</a></h2>
${s.review_count > 0 ? `<p><span class="stars">★</span> <b>${esc(s.rating)}</b> <span class="muted">(${esc(s.review_count)} reviews)</span></p>` : ''}
${s.city ? `<p class="muted">📍 ${esc(s.city)}</p>` : ''}
${s.description ? `<p class="muted">${esc(s.description.length > 90 ? `${s.description.slice(0, 90)}…` : s.description)}</p>` : ''}
${services ? `<div class="chips">${services}</div>` : ''}
<div class="foot">${s.min_price != null ? `<span class="muted">From <b>${esc(s.currency_symbol)} ${esc(Number(s.min_price).toLocaleString('en-US'))}</b></span>` : ''}<span class="view">View</span></div>
<p><a class="details" href="${salonPath(s)}">Prices &amp; reviews</a></p>
</div>
</div>`;
};

// same rule as the salon page: Android browser opens the app (or Play Store),
// everything else opens the salon screen of the web app
const appScript = (env) => `<script>
(function () {
  var ua = navigator.userAgent;
  if (!/Android/i.test(ua) || /FBAN|FBAV|Instagram|; wv\\)/.test(ua)) return;
  var pkg = ${JSON.stringify(env.ANDROID_PACKAGE || 'com.beautibooker.app')};
  var store = 'https://play.google.com/store/apps/details?id=' + pkg;
  document.querySelectorAll('a[data-app]').forEach(function (a) {
    a.href = 'intent://' + ${JSON.stringify(new URL(siteUrl(env)).host)} + a.getAttribute('href') +
      '#Intent;scheme=https;package=' + pkg + ';S.browser_fallback_url=' + encodeURIComponent(store) + ';end';
  });
})();
</script>`;

// uses the same AdSense variables as the salon page; ADS_TEST=1 shows placeholders
const ad = (env, slot) => {
  if (env.ADS_TEST === '1') return '<aside class="ad" style="border:2px dashed #999;border-radius:12px;padding:40px">Test ad</aside>';
  if (!env.ADSENSE_CLIENT || !slot) return '';
  return `<aside class="ad"><small>Advertisement</small>
<ins class="adsbygoogle" style="display:block" data-ad-client="${esc(env.ADSENSE_CLIENT)}" data-ad-slot="${esc(slot)}" data-ad-format="auto" data-full-width-responsive="true"></ins>
<script>(window.adsbygoogle = window.adsbygoogle || []).push({});</script></aside>`;
};

export async function onRequestGet({ env, request }) {
  const n = Math.max(1, parseInt(new URL(request.url).searchParams.get('page'), 10) || 1);
  let rows;
  try {
    rows = await rpc(env, 'list_public_salons', { p_limit: SIZE, p_offset: (n - 1) * SIZE });
  } catch (e) {
    console.error(e);
    return errorPage(env, 503, 'Temporarily unavailable');
  }
  const href = (p) => (p === 1 ? '/salons' : `/salons?page=${p}`);
  return page(env, {
    title: `Salons, spas and service businesses${n > 1 ? ` - page ${n}` : ''} | Beautibooker`,
    description: 'Browse businesses on Beautibooker: see services, prices, opening hours and reviews, then book online.',
    canonical: siteUrl(env) + href(n),
    noindex: rows.length === 0,
    body: `${styles}
<h1>Businesses on Beautibooker</h1>
<p class="muted">See services, prices, opening hours and reviews. Log in to book an appointment.</p>
${rows.length ? `<div class="grid">${rows.map((s, i) => card(s) + (i === 5 && rows.length > 6 ? ad(env, env.ADSENSE_SLOT_1) : '')).join('')}</div>` : '<div class="card">No businesses to show yet.</div>'}
<p>${n > 1 ? `<a class="show" href="${href(n - 1)}">Previous</a> ` : ''}${rows.length === SIZE ? `<a class="show" href="${href(n + 1)}">Next</a>` : ''}</p>
${rows.length ? ad(env, env.ADSENSE_SLOT_2) : ''}
${appScript(env)}`,
  });
}