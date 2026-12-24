// Install only with a dedicated Freeland Ops GA4 stream.
(() => {
  const id = document.currentScript.dataset.measurementId;
  if (location.origin !== 'https://freelandops.com' || !/^G-[A-Z0-9]{10}$/.test(id)) return;
  const key = 'freelandops-analytics';
  const panel = document.getElementById('analytics');
  const settings = document.getElementById('privacy');
  const disabled = navigator.globalPrivacyControl || navigator.doNotTrack === '1';
  let enabled = false;
  let choice;
  try { choice = localStorage.getItem(key); } catch {}

  function start() {
    if (enabled || disabled) return;
    enabled = true;
    window.dataLayer = window.dataLayer || [];
    function tag() { window.dataLayer.push(arguments); }
    tag('consent', 'default', {
      analytics_storage: 'granted', ad_storage: 'denied',
      ad_user_data: 'denied', ad_personalization: 'denied'
    });
    const options = {
      allow_google_signals: false, allow_ad_personalization_signals: false,
      page_location: location.origin + '/',
      page_referrer: document.referrer ? new URL(document.referrer).origin : '',
      cookie_domain: 'none', cookie_expires: 15552000, cookie_update: false
    };
    tag('set', options);
    tag('js', new Date());
    tag('config', id, options);
    const script = document.createElement('script');
    script.async = true;
    script.src = 'https://www.googletagmanager.com/gtag/js?id=' + id;
    document.head.append(script);
    document.querySelectorAll('a[href^="mailto:"]').forEach(link => {
      link.addEventListener('click', () => {
        if (enabled) tag('event', link.classList.contains('button') ? 'project_click' : 'email_click');
      });
    });
    const remaining = new Set([50, 90]);
    function depth() {
      if (!enabled) return;
      const percent = 100 * (scrollY + innerHeight) / document.documentElement.scrollHeight;
      for (const threshold of remaining) {
        if (percent >= threshold) {
          tag('event', 'scroll_' + threshold);
          remaining.delete(threshold);
        }
      }
    }
    window.addEventListener('scroll', depth, {passive:true});
  }

  function choose(allow) {
    try { localStorage.setItem(key, allow ? 'yes' : 'no'); } catch {}
    panel.hidden = true;
    if (allow) return start();
    enabled = false;
    window['ga-disable-' + id] = true;
    for (const name of ['_ga', '_ga_' + id.slice(2)]) {
      document.cookie = name + '=; Max-Age=0; Path=/; Secure';
      document.cookie = name + '=; Max-Age=0; Path=/; Domain=freelandops.com; Secure';
    }
    if (window.dataLayer) location.reload();
  }
  if (disabled) return choose(false);
  settings.hidden = false;
  settings.onclick = () => {
    panel.hidden = false;
    panel.querySelector('button').focus();
  };
  document.getElementById('accept').onclick = () => {
    window['ga-disable-' + id] = false;
    choose(true);
  };
  document.getElementById('decline').onclick = () => choose(false);
  if (choice === 'yes') start();
  else if (choice !== 'no') panel.hidden = false;
})();
