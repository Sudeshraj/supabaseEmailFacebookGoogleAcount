import { rpc, page, errorPage, esc, salonPath, httpsUrl, siteUrl } from '../_shared/site.js';

export async function onRequestGet({ env, params, request }) {
  const id = Number((/^(\d{1,9})(-|$)/.exec(params.slug) || [])[1]);
  if (!id) return errorPage(env, 404, 'Business not found');

  let s;
  try {
    s = await rpc(env, 'get_public_salon', { p_id: id });
  } catch (e) {
    console.error(e);
    return errorPage(env, 503, 'Temporarily unavailable');
  }
  if (!s) return errorPage(env, 404, 'Business not found');

  // one address per business: redirect old names and bare /s/12
  const path = salonPath(s);
  if (new URL(request.url).pathname !== path) {
    return Response.redirect(new URL(path, request.url).toString(), 301);
  }

  const canonical = siteUrl(env) + path;
  const place = [s.city, s.district].filter(Boolean).join(', ');
  const title = `${s.name}${s.city ? ' - ' + s.city : ''} | Book online on Beautibooker`;
  const description = (s.description
    || `Services, prices, opening hours and reviews of ${s.name}${place ? ' in ' + place : ''}.`).slice(0, 160);
  const logo = httpsUrl(s.logo_url);
  const cover = httpsUrl(s.cover_url);

  // link preview (Facebook, WhatsApp): the salon's own details
  const rating = s.review_count > 0 ? `★ ${s.rating} (${s.review_count} reviews)` : '';
  const hours = s.open_time ? `Open ${s.open_time} - ${s.close_time}` : '';
  const prices = s.services.slice(0, 4).map((sv) => {
    const min = Math.min(...sv.variants.filter((v) => v.price != null).map((v) => Number(v.price)));
    return Number.isFinite(min) ? `${sv.name} ${s.currency_symbol} ${min.toLocaleString('en-US')}` : sv.name;
  });
  const ogTitle = [`${s.name}${s.city ? ' - ' + s.city : ''}`, rating, 'Book online'].filter(Boolean).join(' • ');
  const ogDescription = [...prices, hours, place].filter(Boolean).join(' • ').slice(0, 200) || description;

  const jsonLd = {
    '@context': 'https://schema.org',
    '@type': 'LocalBusiness',
    '@id': canonical,
    url: canonical,
    name: s.name,
    description,
    image: cover || logo || undefined,
    address: s.city ? {
      '@type': 'PostalAddress', addressLocality: s.city, addressCountry: s.country_code || undefined,
    } : undefined,
    aggregateRating: s.review_count > 0
      ? { '@type': 'AggregateRating', ratingValue: s.rating, reviewCount: s.review_count } : undefined,
  };

  const groups = new Map();
  for (const v of s.services) {
    if (!groups.has(v.category)) groups.set(v.category, []);
    groups.get(v.category).push(v);
  }
  const appUrl = `/customer/salon-profile?id=${s.id}`;
  const money = (n) => `${esc(s.currency_symbol)} ${esc(Number(n).toLocaleString('en-US'))}`;
  const variant = (v) => {
    const who = [v.gender, v.age && (v.max_age >= 100 ? `${v.age} (${v.min_age}+ yrs)` : `${v.age} (${v.min_age}-${v.max_age} yrs)`)]
      .filter(Boolean).join(' • ');
    const label = v.name?.trim() || who || 'Standard';
    const extra = [v.name?.trim() && who, v.duration > 0 && `${v.duration} min`].filter(Boolean).join(' • ');
    return `<div class="row"><div class="grow">${esc(label)}${extra ? `<br><small>${esc(extra)}</small>` : ''}</div>${v.price != null ? `<b>${money(v.price)}</b>` : ''}<a class="show" data-app href="${appUrl}" rel="nofollow">Book</a></div>`;
  };
  const services = [...groups].map(([category, list]) => `<section class="category"><h3>${esc(category)}</h3>${list.map((sv, i) =>
    `<h4>${i + 1}. ${esc(sv.name)}</h4>${sv.variants.map(variant).join('')}`).join('')}</section>`).join('');

  const offers = s.offers.map((o) => {
    const off = o.discount_type === 'percentage' ? `${Number(o.discount_value)}% OFF`
      : o.discount_type === 'fixed' ? `${money(o.discount_value)} OFF` : 'FREE';
    return `<div class="card offer"><b>${esc(o.title)}</b> - ${off}<br>${esc(o.description)}<br><small>Valid ${esc(o.valid_from)} to ${esc(o.valid_to)}${
      o.points > 0 ? ` • ${esc(o.points)} points` : ''} • conditions apply</small><br><a class="show" data-app href="${appUrl}" rel="nofollow">Claim offer</a></div>`;
  }).join('');

  // hidden value + button: the real value appears only after login
  const locked = (label) => `<p>${label}: <span aria-hidden="true">••••••••••</span>
<a class="show" data-app href="${appUrl}" rel="nofollow">Show</a></p>`;
  const social = [['Facebook', s.facebook_url], ['YouTube', s.youtube_url], ['TikTok', s.tiktok_url]]
    .filter(([, url]) => httpsUrl(url))
    .map(([label, url]) => `<a class="show" href="${esc(url)}" target="_blank" rel="noopener nofollow ugc">${label}</a>`).join('');

  // same rule as list_public_salons: empty profiles stay out of Google
  const thin = !s.description?.trim() && s.services.length === 0;

  // manual AdSense units: each one shows only when its variable is set
  // ADS_TEST=1 shows placeholder boxes to check the positions (no AdSense request)
  const ad = (slot) => (env.ADS_TEST === '1' && !thin
    ? '<aside class="ad" style="border:2px dashed #999;border-radius:12px;padding:40px">Test ad</aside>'
    : !thin && env.ADSENSE_CLIENT && slot ? `<aside class="ad"><small>Advertisement</small>
<ins class="adsbygoogle" style="display:block" data-ad-client="${esc(env.ADSENSE_CLIENT)}" data-ad-slot="${esc(slot)}" data-ad-format="auto" data-full-width-responsive="true"></ins>
<script>(window.adsbygoogle = window.adsbygoogle || []).push({});</script></aside>` : '');

  const body = `
<style>
#shareBox button{background:none;font:inherit;cursor:pointer;padding:8px 18px}
#shareBox[hidden],#shareBox [hidden]{display:none}
.ad{margin:32px 0;text-align:center;overflow:hidden}
.ad:has(ins[data-ad-status="unfilled"]){display:none}
</style>
${cover ? `<img class="cover" src="${esc(cover)}" alt="${esc(s.name)}">` : '<div class="cover"></div>'}
<div class="head">${logo ? `<img class="logo" src="${esc(logo)}" alt="">` : `<div class="logo" aria-hidden="true">✂</div>`}
<div class="actions">
<a class="round" data-app href="${appUrl}" rel="nofollow" title="Book appointment" aria-label="Book appointment">📅</a>
<a class="round vip" data-app href="${appUrl}" rel="nofollow" title="VIP booking" aria-label="VIP booking">★</a>
<button class="round" id="share" type="button" title="Share" aria-label="Share">↗</button>
<a class="round" data-app href="${appUrl}" rel="nofollow" title="Follow" aria-label="Follow">♡</a>
</div></div>
<div class="card" id="shareBox" hidden>
<button class="show" id="shareMore" type="button">Share</button>
<button class="show" id="copyLink" type="button">Copy link</button>
</div>
<div class="card">
<h1>${esc(s.name)}</h1>
<p>${s.review_count > 0 ? `<span class="stars">★</span> <b>${esc(s.rating)}</b> <span class="muted">(${esc(s.review_count)} reviews)</span> • ` : ''}<span class="muted">${esc(s.followers)} followers</span></p>
${place ? `<p class="muted">📍 ${esc(place)}</p>` : ''}
${s.open_time ? `<p class="muted">🕒 ${esc(s.open_time)} - ${esc(s.close_time)} <span id="now"></span></p>` : ''}
</div>
${services ? `<h2>Service Menu</h2>${services}` : ''}
<a class="btn" data-app href="${appUrl}" rel="nofollow">Book appointment</a>
${ad(env.ADSENSE_SLOT_1)}
${offers ? `<h2>🔥 Special Offers</h2>${offers}` : ''}
${s.description ? `<h2>About</h2><div class="card">${esc(s.description)}</div>` : ''}
${s.has_phone || s.has_email || s.has_address ? `<h2>Contact &amp; Location</h2><div class="card">
${s.has_phone ? locked('📞 Phone') : ''}
${s.has_email ? locked('✉️ Email') : ''}
${s.has_address ? locked('📍 Address') : ''}
</div>` : ''}
${social ? `<h2>Follow Us</h2><p>${social}</p>` : ''}
${s.reviews.length ? `<h2>Customer reviews</h2>${s.reviews.map((r) =>
    `<div class="card"><span class="stars">${'★'.repeat(r.rating)}</span><br>${esc(r.comment)}</div>`).join('')}` : ''}
<p><a data-app href="${appUrl}" rel="nofollow">Report this business</a></p>
${ad(env.ADSENSE_SLOT_2)}
<script>
(function () {
  // Android browser: open the app, or Play Store when it is not installed.
  // Facebook / Instagram in-app browsers block intent links, so they stay on the web.
  var ua = navigator.userAgent;
  if (!/Android/i.test(ua) || /FBAN|FBAV|Instagram|; wv\\)/.test(ua)) return;
  var pkg = ${JSON.stringify(env.ANDROID_PACKAGE || 'com.beautibooker.app')};
  var store = 'https://play.google.com/store/apps/details?id=' + pkg;
  document.querySelectorAll('a[data-app]').forEach(function (a) {
    a.href = 'intent://' + ${JSON.stringify(new URL(siteUrl(env)).host)} + a.getAttribute('href') +
      '#Intent;scheme=https;package=' + pkg + ';S.browser_fallback_url=' + encodeURIComponent(store) + ';end';
  });
})();
(function () {
  var el = document.getElementById('now'); if (!el) return;
  var t = new Intl.DateTimeFormat('en-GB', { hour: '2-digit', minute: '2-digit', hourCycle: 'h23', timeZone: ${JSON.stringify(s.timezone || 'Asia/Colombo').replace(/</g, '\\u003c')} }).format(new Date());
  var o = ${JSON.stringify(s.open_time)}, c = ${JSON.stringify(s.close_time)};
  var open = c < o ? t >= o || t <= c : t >= o && t <= c;
  el.textContent = open ? 'Open Now' : 'Closed';
  el.className = 'pill ' + (open ? 'open' : 'closed');
})();
(function () {
  var btn = document.getElementById('share'), box = document.getElementById('shareBox');
  var copy = document.getElementById('copyLink'), more = document.getElementById('shareMore');
  var url = location.href;
  btn.onclick = function () { box.hidden = !box.hidden; };
  if (!navigator.share) more.hidden = true;
  more.onclick = function () {
    box.hidden = true;
    navigator.share({ title: document.title, url: url }).catch(function () {});
  };
  function copied() { copy.textContent = 'Link copied ✓'; setTimeout(function () { copy.textContent = 'Copy link'; box.hidden = true; }, 1500); }
  // fallback for in-app browsers where the clipboard API is blocked
  function manual() {
    var t = document.createElement('textarea'); t.value = url; document.body.appendChild(t); t.select();
    var ok = false; try { ok = document.execCommand('copy'); } catch (e) {}
    t.remove();
    if (ok) copied(); else copy.textContent = url;
  }
  copy.onclick = function () {
    if (navigator.clipboard) navigator.clipboard.writeText(url).then(copied, manual); else manual();
  };
})();
</script>`;

  return page(env, { title, description, ogTitle, ogDescription, canonical, image: cover || logo, jsonLd, body, noindex: thin, loginUrl: appUrl });
}