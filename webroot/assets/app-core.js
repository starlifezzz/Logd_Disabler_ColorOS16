/* app-core.js — WebUI 纯函数层（无 DOM / 无 ksu 依赖，可被 Node 直接 require 单测）
 * 由 index.html 在 features.js 之后、主 <script> 之前以经典脚本引入（挂为全局函数）。
 * Vue methods 只保留薄包装，逻辑单一来源在本文件。
 */
(function(root) {
  'use strict';

  // 项所属分组反查（两种详情的 header tag 统一显示分组名）
  function coreGroupOf(key, features) {
    var gname = '';
    (features || []).forEach(function(g) { (g.items || []).forEach(function(i) { if (i.key === key) gname = g.group; }); });
    return gname;
  }

  // item.detail → 只输出「原理」与「代价」两段（代价显示名统一为「风险」），其余段不进弹窗
  function coreDetailSegs(itemOrText) {
    var rows = [];
    // 【R2】接受 item（读 item.detail）或已选好的 detail 文本（子包行传本行 subDetails）
    var text = (typeof itemOrText === 'string') ? itemOrText : String(itemOrText && itemOrText.detail || '');
    String(text).split(/\n\n+/).forEach(function(s) {
      var m = s.trim().match(/^([^：:]{1,8})[：:]\s*([\s\S]+)$/);
      if (!m) return;
      var k = m[1].trim();
      if (k === '原理') rows.push({ type: 'seg', k: '原理', v: m[2].trim() });
      else if (k === '代价') rows.push({ type: 'seg', k: '风险', v: m[2].trim() });
    });
    return rows;
  }

  // 解析「mtime|size|path」行；非法行/非法路径直接丢弃（路径白名单见 _doImportConfig）
  function coreParseImportList(out) {
    var list = [];
    var pad = function(n) { return ('0' + n).slice(-2); };
    String(out || '').split('\n').forEach(function(ln) {
      ln = ln.trim();
      if (!ln) return;
      var p = ln.split('|');
      if (p.length < 3) return;
      var ts = parseInt(p[0], 10);
      var size = parseInt(p[1], 10);
      var path = p.slice(2).join('|');
      if (!isFinite(ts)) return;
      if (!/^\/storage\/emulated\/0\/Download\/[A-Za-z0-9._-]+\.json$/.test(path)) return;
      var d = new Date(ts * 1000);
      list.push({
        path: path,
        name: path.split('/').pop(),
        size: isFinite(size) ? size : 0,
        ts: ts,
        date: d.getFullYear() + '-' + pad(d.getMonth() + 1) + '-' + pad(d.getDate())
            + ' ' + pad(d.getHours()) + ':' + pad(d.getMinutes())
      });
    });
    list.sort(function(a, b) { return b.ts - a.ts; });
    return list;
  }

  // ---------- 解析 verifyCmd 输出中的每个包状态 ----------
  // 【方案 A】精确状态机：verifyCmd 输出形如
  //   "com.oplus.xxx:disabled"  (pm 已禁用)
  //   "com.oplus.xxx:enabled"   (pm 已启用/可见)
  //   "com.oplus.xxx:missing"   (包不存在/已卸载)
  // 不再使用"已禁用(进程已停)"这类歧义文本——进程状态由
  // Debug 面板独立 pidof 检测，不参与 pm 启用/禁用判定。
  // 参数 pkgStates = this.pkgStates（原地更新），item = FEATURES 项。
  function coreParsePkgStates(pkgStates, item, output) {
    if (!item.pkgs || !output) return;
    // 防御：确保 pkgStates[item.key] 已初始化（总开关合成 item 首次调用前可能未预置）
    if (!pkgStates[item.key]) {
      pkgStates[item.key] = {};
      item.pkgs.forEach(function(p) { pkgStates[item.key][p] = 'unknown'; });
    }
    var lines = String(output).split('\n');
    item.pkgs.forEach(function(p) {
      var matched = false;
      lines.forEach(function(l) {
        var idx = l.indexOf(':');
        if (idx > 0 && l.indexOf(p) >= 0) {
          var tail = l.slice(idx + 1).trim();
          // 【方案 A】精确 token 匹配，杜绝子串误判
          if (tail === 'disabled' || tail.indexOf('disabled') === 0) {
            pkgStates[item.key][p] = 'disabled';
          } else if (tail === 'missing' || tail.indexOf('missing') === 0) {
            pkgStates[item.key][p] = 'missing';
          } else if (tail === 'enabled' || tail.indexOf('enabled') === 0) {
            pkgStates[item.key][p] = 'enabled';
          }
          matched = true;
        }
      });
      if (!matched) pkgStates[item.key][p] = 'unknown';
    });
  }

  // ---------- 配置清洗（v2.3.22）----------
  // 【为什么需要】config.json 是"用户配置 + 历史遗留"的混合体，会积累三类死数据：
  //   ① 旧版本有、新版本已删除的开关（如 v2.3.22 删掉的 extra_kernel_optimization）
  //   ② 旧备份导入进来的未知键
  //   ③ _keep 里已不在本组 pkgs 的包名（功能裁剪后残留）
  // 这些键 service.sh 读不到（它按已知键 grep），但会永久留在文件里：污染 config、
  // 让 audit11 的"孤儿键"检查报红，将来同名复用还会突然生效。
  // 本函数把它们清掉，返回 { cfg, dropped, trimmed } 供调用方记日志。
  function coreSanitizeConfig(cfg, features) {
    var allowed = {}, pkgOf = {}, defaultOn = {};
    (features || []).forEach(function(g) {
      (g.items || []).forEach(function(i) {
        allowed[i.key] = true;
        if (i.defaultOn) defaultOn[i.key] = true;
        if (i.subGroupKey) allowed[i.subGroupKey] = true;
        if (i.pkgs && i.pkgs.length) pkgOf[i.key] = i.pkgs;
      });
    });
    var out = { version: 2 }, dropped = [], trimmed = [], materialized = [];
    // 【v2.3.29】默认启用项（defaultOn:true，如 bootfix_masterkey）：
    //   config 里没有这个键时必须补成 true。否则 UI 显示"关"，
    //   而 service.sh 用 is_off（缺键=开）判定 → 界面与真实行为相反。
    var fillDefaults = function() {
      Object.keys(defaultOn).forEach(function(k) {
        if (!(k in out)) { out[k] = true; materialized.push(k); }
      });
      return { cfg: out, dropped: dropped, trimmed: trimmed, materialized: materialized };
    };
    if (!cfg || typeof cfg !== 'object') return fillDefaults();
    Object.keys(cfg).forEach(function(k) {
      if (k === 'version') return;
      var m = /^([a-z0-9_]+)_keep$/.exec(k);
      if (m) {
        var list = pkgOf[m[1]];
        if (!list) { dropped.push(k); return; }          // 主键已不存在 → 白名单一起删
        var raw = String(cfg[k] || '').split(',').filter(function(x) { return x.trim(); });
        var kept = raw.map(function(x) { return x.trim(); }).filter(function(x) { return list.indexOf(x) >= 0; });
        if (kept.length !== raw.length) trimmed.push(k);
        if (kept.length) out[k] = kept.join(',');
        return;
      }
      if (!allowed[k]) { dropped.push(k); return; }       // 未知键 → 丢弃
      var v = cfg[k];
      // 【v2.3.22】兼容历史/手改的字符串布尔：service.sh 的 is_on 只认裸 true，
      // 字符串 "true" 会被静默当成"关"→ 这里归一为布尔，避免开关假关闭。
      if (v === true || v === 'true' || v === '1' || v === 1) out[k] = true;
      else if (v === false || v === 'false' || v === '0' || v === 0) out[k] = false;
      else dropped.push(k + '(值非法)');                  // 其余 → 丢弃，避免静默当成关
    });
    return fillDefaults();
  }

  var api = {
    coreGroupOf: coreGroupOf,
    coreDetailSegs: coreDetailSegs,
    coreParseImportList: coreParseImportList,
    coreParsePkgStates: coreParsePkgStates,
    coreSanitizeConfig: coreSanitizeConfig
  };
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  root.coreGroupOf = coreGroupOf;
  root.coreDetailSegs = coreDetailSegs;
  root.coreParseImportList = coreParseImportList;
  root.coreParsePkgStates = coreParsePkgStates;
  root.coreSanitizeConfig = coreSanitizeConfig;
})(typeof window !== 'undefined' ? window : globalThis);
