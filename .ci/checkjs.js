const fs = require('fs');
const path = require('path');
const WEB = path.join(__dirname, '..', 'webroot');
const html = fs.readFileSync(path.join(WEB, 'index.html'), 'utf8');
// 抽取所有内联 <script>（排除 src= 外链）
const re = /<script(?![^>]*\ssrc=)[^>]*>([\s\S]*?)<\/script>/g;
let m, i = 0, ok = true;
while ((m = re.exec(html))) {
  i++;
  const code = m[1];
  try {
    new Function(code);
    console.log(`script#${i}: OK (${code.length} chars)`);
  } catch (e) {
    ok = false;
    console.log(`script#${i}: FAIL -> ${e.message}`);
  }
}
if (!i) { console.log('no inline script found'); ok = false; }
// v2.3.39：拆分到 assets/ 的应用自有脚本（features.js / app-core.js）同样必须语法合法
//   （vendor 的 vue/mdui/webcomponents 是上游压缩产物，不在此列）
for (const f of ['features.js', 'app-core.js']) {
  const p = path.join(WEB, 'assets', f);
  try {
    new Function(fs.readFileSync(p, 'utf8'));
    console.log(`assets/${f}: OK`);
  } catch (e) {
    ok = false;
    console.log(`assets/${f}: FAIL -> ${e.message}`);
  }
}
process.exit(ok ? 0 : 1);
