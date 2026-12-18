// Build www/ for the iPhone app from the web version (../index.html).
// Same page, but offline: no CDNs, local font, Capacitor core instead of the web ggwave build.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const app = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const www = path.join(app, 'www');
fs.rmSync(www, { recursive: true, force: true });
fs.mkdirSync(path.join(www, 'fonts'), { recursive: true });

let html = fs.readFileSync(path.join(app, '..', 'index.html'), 'utf8');
const swap = (from, to) => {
  if (!html.includes(from)) throw new Error('build-www: not found in index.html: ' + from);
  html = html.replace(from, to);
};
swap('<link rel="preconnect" href="https://fonts.googleapis.com">\n', '');
swap(/<link href="https:\/\/fonts\.googleapis\.com[^>]*>/.exec(html)?.[0] ?? '<link href="https://fonts.googleapis.com',
  '<style>@font-face{font-family:VT323;src:url(fonts/VT323-Regular.ttf) format("truetype");font-display:swap}</style>');
swap('<script src="https://cdnjs.cloudflare.com/ajax/libs/qrcodejs/1.0.0/qrcode.min.js"></script>',
  '<script src="capacitor.js"></script>\n<script src="qrcode.min.js"></script>');
swap('<script src="https://cdn.jsdelivr.net/npm/ggwave@0.4.0/ggwave.js"></script>', '');
if (/https:\/\/(cdn|fonts)\./.test(html.replace(/href="https:\/\/github\.com[^"]*"/g, '')))
  throw new Error('build-www: a CDN reference is left');

fs.writeFileSync(path.join(www, 'index.html'), html);
fs.copyFileSync(path.join(app, 'node_modules/@capacitor/core/dist/capacitor.js'), path.join(www, 'capacitor.js'));
fs.copyFileSync(path.join(app, 'vendor/qrcode.min.js'), path.join(www, 'qrcode.min.js'));
for (const f of ['VT323-Regular.ttf', 'OFL.txt'])
  fs.copyFileSync(path.join(app, 'vendor/fonts', f), path.join(www, 'fonts', f));
console.log('www built');
