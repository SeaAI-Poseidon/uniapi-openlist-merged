import fs from 'node:fs';
const [file, siteUrl, port] = process.argv.slice(2);
let cfg = {};
try { cfg = JSON.parse(fs.readFileSync(file, 'utf8')); } catch {}
cfg.site_url = siteUrl.startsWith('http') ? siteUrl : '';
cfg.scheme = { ...(cfg.scheme||{}), address: '127.0.0.1', http_port: Number(port), https_port: -1, force_https: false };
fs.mkdirSync(new URL('.', `file://${file}`).pathname, { recursive: true });
fs.writeFileSync(file, JSON.stringify(cfg, null, 2));
console.log('[entrypoint] openlist config site_url=' + (cfg.site_url||'(empty, set PUBLIC_ORIGIN)') + ' port=' + port);
