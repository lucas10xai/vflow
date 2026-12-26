// Luật áp vào host và các tên miền con, không áp cho URL hoặc khớp giữa một nhãn DNS.
const HOST_RE = /^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)*[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/;

/** @param {string} host */
const isHost = (host) => host.length <= 253 && HOST_RE.test(host);

/** @param {unknown} rules @param {(mode:unknown) => boolean} isRuleMode */
export function validateSiteRules(rules, isRuleMode) {
  if (!rules || typeof rules !== 'object' || Array.isArray(rules)) throw new TypeError('site_rules phải là object { host: chế độ }');
  const entries = Object.entries(rules);
  if (entries.length > 100) throw new TypeError('site_rules tối đa 100 mục');
  for (const [host, mode] of entries) {
    if (!isHost(host) || host.startsWith('www.')) throw new TypeError('site_rules: host phải viết thường, không có tiền tố www.');
    if (!isRuleMode(mode)) throw new TypeError('site_rules: chế độ không hợp lệ');
  }
  return { ...rules };
}

/** @param {unknown} site @param {Record<string,string>} rules @returns {string|null} */
export function matchSiteRule(site, rules) {
  if (typeof site !== 'string') return null;
  let host = site.toLowerCase().replace(/\.$/, '');
  if (!isHost(host)) return null;
  if (host.startsWith('www.')) host = host.slice(4);
  while (true) {
    if (Object.hasOwn(rules, host)) return rules[host];
    const dot = host.indexOf('.');
    if (dot < 0) return null;
    host = host.slice(dot + 1);
  }
}
