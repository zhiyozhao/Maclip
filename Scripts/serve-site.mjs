import http from 'node:http';
import {readFile, stat} from 'node:fs/promises';
import {resolve, extname, sep} from 'node:path';

const root = resolve(import.meta.dirname, '../site');
const types = {'.html':'text/html; charset=utf-8','.css':'text/css; charset=utf-8','.js':'text/javascript; charset=utf-8','.png':'image/png'};
http.createServer(async (request, response) => {
  try {
    const url = new URL(request.url, 'http://127.0.0.1');
    if (url.pathname === '/__preview/readme') {
      const english = url.searchParams.get('lang') === 'en';
      const markdown = await readFile(resolve(root, english ? '../README.en.md' : '../README.md'), 'utf8');
      const intro = markdown.split(english ? '## Install' : '## 安装')[0]
        .replace(/src="site\//g, 'src="/')
        .replace(/`([^`]+)`/g, '<code>$1</code>');
      response.writeHead(200, {'Content-Type':'text/html; charset=utf-8'});
      response.end('<!doctype html><meta charset="utf-8"><title>Maclip README preview</title><style>body{max-width:900px;margin:50px auto;padding:0 24px;font:17px/1.8 -apple-system,BlinkMacSystemFont,sans-serif;color:#242427}h1{margin-bottom:25px}img{max-width:100%;height:auto}a{color:#2463c9}code{background:#f1f1f3;padding:2px 5px;border-radius:4px}p{margin:24px 0}</style>' + intro);
      return;
    }
    const path = resolve(root, '.' + decodeURIComponent(url.pathname));
    if (path !== root && !path.startsWith(root + sep)) throw Error('outside site');
    const target = (await stat(path)).isDirectory() ? resolve(path, 'index.html') : path;
    response.writeHead(200, {'Content-Type':types[extname(target)] || 'application/octet-stream'});
    response.end(await readFile(target));
  } catch {
    response.writeHead(404); response.end('Not found');
  }
}).listen(4173, '127.0.0.1', () => console.log('Preview: http://127.0.0.1:4173/'));
