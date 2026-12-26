/* check_spec.js — spec/features.json ↔ 各处清单一致性校验（v2.3.39）
 * 单向声明源：spec/features.json（人工维护/抽取的索引），校验以下各处与之一致：
 *   ① lib/common.sh 的 ALL_KEYS / KEEP_KEYS / DEFAULT_ON_KEYS
 *   ② webroot/assets/features.js 的 FEATURES（key / subGroupKey / defaultOn / pkgs）
 *   ③ uninstall.sh 的 ALL_PKGS 必须覆盖 FEATURES 声明的全部包（可逆性超集）
 * 不做代码生成；不一致即 exit 1 并列出差异。
 */
const fs = require('fs'), path = require('path');
const SRC = path.resolve(__dirname, '..');
let P = 0, F = 0;
const ok = m => { P++; console.log('  ✅ ' + m); };
const no = m => { F++; console.log('  ❌ ' + m); };

const spec = JSON.parse(fs.readFileSync(path.join(SRC, 'spec/features.json'), 'utf8'));
const sh = fs.readFileSync(path.join(SRC, 'lib/common.sh'), 'utf8');
const featSrc = fs.readFileSync(path.join(SRC, 'webroot/assets/features.js'), 'utf8');
const uni = fs.readFileSync(path.join(SRC, 'uninstall.sh'), 'utf8');

const s0 = featSrc.indexOf('var FEATURES = ['), e0 = featSrc.indexOf('\n];', s0);
if (s0 < 0 || e0 < 0) { no('features.js 中找不到 var FEATURES = [ ... ];'); process.exit(1); }
const FEATURES = eval('(' + featSrc.slice(s0, e0 + 3).replace(/^var FEATURES = /, '').replace(/;\s*$/, '') + ')');

const splitList = (name) => {
  const m = sh.match(new RegExp('^' + name + '="([^"]*)"', 'm'));
  return m ? m[1].split(/\s+/).filter(Boolean) : null;
};
const lines = (name) => { const v = splitList(name); return v || []; };

// ---- ① shell 侧三张表 ----
const ak = lines('ALL_KEYS'), kk = lines('KEEP_KEYS'), dk = lines('DEFAULT_ON_KEYS');
const diff = (a, b) => {
  const sa = new Set(a), sb = new Set(b);
  return { onlyA: [...sa].filter(x => !sb.has(x)), onlyB: [...sb].filter(x => !sa.has(x)) };
};
{
  const d = diff(spec.keys, ak);
  if (!ak.length) no('lib/common.sh 读不到 ALL_KEYS');
  else if (d.onlyA.length || d.onlyB.length) no(`spec.keys ↔ ALL_KEYS 不一致 onlySpec=[${d.onlyA}] onlyShell=[${d.onlyB}]`);
  else ok(`spec.keys == ALL_KEYS（${ak.length} 键）`);
}
{
  const d = diff(spec.keep_keys, kk);
  if (!kk.length) no('lib/common.sh 读不到 KEEP_KEYS');
  else if (d.onlyA.length || d.onlyB.length) no(`spec.keep_keys ↔ KEEP_KEYS 不一致 onlySpec=[${d.onlyA}] onlyShell=[${d.onlyB}]`);
  else ok(`spec.keep_keys == KEEP_KEYS（${kk.length} 键）`);
}
{
  const d = diff(spec.default_on, dk);
  if (d.onlyA.length || d.onlyB.length) no(`spec.default_on ↔ DEFAULT_ON_KEYS 不一致 onlySpec=[${d.onlyA}] onlyShell=[${d.onlyB}]`);
  else ok(`spec.default_on == DEFAULT_ON_KEYS（[${dk.join(',')}]）`);
}

// ---- ② spec.features ↔ FEATURES ----
const flat = [];
FEATURES.forEach(g => (g.items || []).forEach(i => flat.push(i)));
const fromFeat = flat.map(i => {
  const o = { key: i.key };
  if (i.subGroupKey) o.subGroupKey = i.subGroupKey;
  if (i.defaultOn) o.defaultOn = true;
  if (i.pkgs && i.pkgs.length) o.pkgs = [...i.pkgs];
  return o;
});
const norm = (x) => JSON.stringify({ key: x.key, subGroupKey: x.subGroupKey || null, defaultOn: !!x.defaultOn, pkgs: x.pkgs || [] });
const mSpec = new Map(spec.features.map(x => [x.key, norm(x)]));
const mFeat = new Map(fromFeat.map(x => [x.key, norm(x)]));
{
  const issues = [];
  for (const [k, v] of mSpec) {
    if (!mFeat.has(k)) issues.push(`spec 有 WebUI 无: ${k}`);
    else if (mFeat.get(k) !== v) issues.push(`结构不一致: ${k}\n       spec: ${v}\n       webui: ${mFeat.get(k)}`);
  }
  for (const k of mFeat.keys()) if (!mSpec.has(k)) issues.push(`WebUI 有 spec 无: ${k}`);
  if (issues.length) no('spec.features ↔ FEATURES 不一致:\n       ' + issues.join('\n       '));
  else ok(`spec.features ↔ FEATURES 一致（${spec.features.length} 项，含 subGroupKey/defaultOn/pkgs）`);
}
// 全键覆盖：features.key + subGroupKey === keys
{
  const allKeys = new Set(spec.keys);
  const seen = new Set();
  for (const f of spec.features) { seen.add(f.key); if (f.subGroupKey) seen.add(f.subGroupKey); }
  const miss = [...allKeys].filter(k => !seen.has(k));
  const extra = [...seen].filter(k => !allKeys.has(k));
  if (miss.length || extra.length) no(`spec 内部自洽失败: keys 缺 item=[${miss}] item 多出=[${extra}]`);
  else ok('spec.keys 恰好 = features 的 key ∪ subGroupKey');
}

// ---- ③ uninstall.sh ALL_PKGS 超集 ----
{
  const mBlock = uni.match(/^ALL_PKGS="([\s\S]*?)"/m);
  const block = mBlock ? mBlock[1] : '';
  const uniPkgs = new Set([...block.matchAll(/\b((?:com|org|net|io)\.[a-z0-9_]+(?:\.[a-z0-9_]+)+)\b/g)].map(m => m[1]));
  const need = new Set();
  spec.features.forEach(f => (f.pkgs || []).forEach(p => need.add(p)));
  const gap = [...need].filter(p => !uniPkgs.has(p));
  if (!uniPkgs.size) no('uninstall.sh 读不到 ALL_PKGS 包名');
  else if (gap.length) no(`uninstall ALL_PKGS 缺 FEATURES 包: ${gap.join(', ')}`);
  else ok(`uninstall ALL_PKGS（${uniPkgs.size} 包）覆盖 FEATURES 全部声明包（${need.size} 包）`);
}

console.log(`\n════════ spec 校验: ${P} 通过 / ${F} 失败 ════════`);
process.exit(F ? 1 : 0);
