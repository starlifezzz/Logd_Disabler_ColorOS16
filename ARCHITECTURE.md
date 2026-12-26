# 架构说明（Logd_Disabler_ColorOS16）

> 本文件是仓库结构与核心契约的索引。事故时间线与取证过程在 `coloros.md`，
> 面向用户的说明在 `README.md`。两者与本文件冲突时，以脚本与 `.ci/` 断言的实际内容为准。

## 1. 目录结构

```
.
├── module.prop              模块元数据（id/version/versionCode/updateJson）—— 版本号唯一来源
├── module.yaml              KernelSU Modules 上架元数据（不进 zip）
├── customize.sh             安装期：环境检测、旧模块清理、记录 boot_id
├── post-fs-data.sh          post-fs-data：软重启门控 / 并发锁 / bootloop / SELinux / bind 挂载
├── service.sh               late_start：配置迁移 + 包禁用表驱动 + 特殊功能块
├── boot-completed.sh        开机完成：计数清零、健康回滚、hosts 复核、DevLock 兜底、温控补刀
├── uninstall.sh             卸载：按归属基线恢复（必须自包含，不依赖 lib/）
├── cloud_hosts.sh           共享库（被 4 个脚本 source）：云控域名 hosts 合并/卸载
├── lib/common.sh            共享库（service/post-fs-data/boot-completed source）：日志 / 配置读取 / late-load / pmx / 开关键表
├── sepolicy.rule            SELinux 规则（KernelSU 自动加载）
├── cnss_diag_*.conf         WiFi 日志配置覆写源文件
├── webroot/
│   ├── index.html           WebUI 模板 + 应用逻辑（KSU 静态页，无构建步骤）
│   └── assets/
│       ├── features.js      功能定义表（window.FEATURES）：开关元数据 / 包列表 / 检测命令
│       ├── app-core.js      纯函数（配置清洗 / 导入列表解析 / 包状态解析 / 详情分段）
│       ├── app.*.css        L2 分层样式：tokens → base → components → pages → theme.crt
│       └── (vue/mdui/webcomponents/字体，全部本地 vendor)
├── spec/features.json       单一数据源的声明清单（供 .ci/check_spec.js 校验一致性；不进 zip）
├── .ci/                     门禁与工具（不进 zip）
└── .github/workflows/       tag 发版流水线
```

## 2. 运行时生命周期（KernelSU 执行顺序）

| 阶段 | 脚本 | 关键动作 |
|---|---|---|
| 安装 | `customize.sh` | 解压、权限、ColorOS 检测、旧模块清理、记录当前 boot_id |
| post-fs-data | `post-fs-data.sh` | boot_id 相同 → 直接退出（软重启重放保护）；原子 mkdir 并发锁；bootloop 计数；logd/OTA/WiFi/蓝牙/采集/温控档位表 bind；hosts 合并；oiface 属性 |
| late_start | `service.sh` | 等 PMS 就绪；包归属基线自举；`PKG_TABLE` 表驱动禁用/恢复；17 个特殊功能块；hosts 延后 8s 再合并；写 `service_status.log` |
| boot_completed | `boot-completed.sh` | 计数清零、health 回滚、hosts 最终复核、DevLock 兜底、温控补刀与时序自愈 |
| 卸载 | `uninstall.sh` | 基线回滚包（只 `pm enable`）、umount、恢复属性/内核参数/温控、清理数据目录 |

临时 root（late-load）：`lib/common.sh` 的 `is_late_load_root()` 判定（`KSU_LATE_LOAD=1` /
`KSU_RUNTIME_MODE=late-load` / `ksud debug info` 兜底），置 `LATE_LOAD_ROOT=1` 后持久化写入段
（`pm disable-user`、`persist.*`、`Settings.Global`）全部跳过，瞬态操作（bind/sysctl/pkill/hosts）保留。

## 3. 数据契约

| 路径 | 写入者 | 读取者 | 说明 |
|---|---|---|---|
| `/data/adb/coloros_optimize/config.json` | WebUI（唯一写入者） | `service.sh` / `post-fs-data.sh` / `boot-completed.sh` / `cloud_hosts.sh` | `version` + 38 个布尔键（`ALL_KEYS`）+ `*_keep` 白名单 |
| `/data/adb/coloros_optimize/{perf.json,.guide_shown}` | WebUI | WebUI | 性能基准 / 引导标记 |
| `/data/adb/logd_disabler/service.log` | `service.sh` / `boot-completed.sh` | 用户 / WebUI | 2000 行轮转保留 500 |
| `/data/adb/logd_disabler/post-fs-data.log` | `post-fs-data.sh` | 排障 | 每次冷启动清空，uptime 时间戳 |
| `/data/adb/logd_disabler/pkg_orig_state.txt` | `service.sh`（首次触碰前） | `service.sh` / `uninstall.sh` | 包归属基线 `pkg|enabled|disabled|missing` |
| `/data/adb/logd_disabler/service_status.log` | `service.sh` | WebUI | `running` → `ok` + 摘要 |
| `/data/adb/logd_disabler/webui_state.json` | WebUI | WebUI / `audit11.js` | 检测结果快照 |
| `/data/adb/coloros_optimize_boot_count` / `_bootloop_flag` | post-fs-data / boot-completed | 同左 | 开机次数与自动禁用标记 |
| `/data/adb/logd_disabler/{.last_boot_id,.post-fs-data.lock}` | post-fs-data / customize | post-fs-data | 软重启门控与并发锁 |

配置读取：所有脚本统一用 `lib/common.sh` 的 `is_on` / `is_off` / `get_keep`（正则逐键匹配
`"key": true`）。`is_off` 只用于默认启用项（当前 `bootfix_masterkey`），语义是「键缺失 = 开」。

> **`config.json` 只由 WebUI 写入，禁止手改。** 两个后果都是代码直读得出的：
> ① `is_on`（`lib/common.sh:36-43`）是正则逐键查找 `"key": true`，手写错格式/键名即被当成关；
> ② 文件损坏或缺 `version` 键时 `service.sh:109-139` 会兜底重建为**全 false** 配置，下次开机
> 所有项走「关闭」分支 → 已禁用包被全量 `pm enable` 恢复（`*_keep` 白名单同理，写错等于丢白名单）。
> 需要重置时删掉该文件重启即可（脚本会生成全 false 默认配置），或直接用 WebUI 操作。

## 4. 开关键与包清单（单一事实的来源关系）

- `lib/common.sh` 的 `ALL_KEYS`（38 键）、`KEEP_KEYS`、`DEFAULT_ON_KEYS` 是 shell 侧唯一列表。
- `webroot/assets/features.js` 的 `FEATURES` 是 WebUI 侧唯一定义，其中 `key` + `subGroupKey` 必须与 `ALL_KEYS` 一一对应。
- `service.sh` 的 `PKG_TABLE`（表驱动 23 键）与特殊功能块里的 `disable_pkg` 调用是服务端执行清单。
- `uninstall.sh` 的 `ALL_PKGS` 是恢复超集（含历史上被禁过的死包名，见文件内注释）。
- `spec/features.json` 是上述多处清单的声明式索引；`.ci/check_spec.js` 只做**一致性校验**（不生成代码），
  任一处漏改即红。

## 5. 门禁体系（`.ci/`，改完必跑）

| 命令 | 作用 |
|---|---|
| `sh .ci/verify_v239.sh` | 全量静态断言（A–K / F6–F24），含语法、键表、锚点、防回归 |
| `node .ci/audit_webui.js` | WebUI 沙箱执行：Vue 绑定、标签配平、CSS 类交叉、CSS 值/重复/孤儿 |
| `node .ci/checkjs.js` | 内联脚本 + `assets/*.js` 语法检查 |
| `node .ci/xmap2.js` / `xmap3.js` | 服务端执行键 ↔ WebUI `FEATURES` 逐包/分支/方向对拍 |
| `sh .ci/audit_module.sh` | 模块静态审计：KSU 红线、黑名单、可逆性、版本一致性、late-load |
| `node .ci/check_spec.js` | `spec/features.json` ↔ 各处清单一致性 |
| `sh .ci/sandbox_late_load.sh` | 离线块沙箱：从真实脚本抽块 + 桩命令跑 late-load 门控场景 |
| `node .ci/audit11.js` | 设备快照核对（先 `sh .ci/grab_device_snapshot.sh` 抓 4 件套） |
| `python3 .ci/build_zip.py` | 打包 + CI 同款自检（本地与 workflow 共用同一入口） |

## 6. 打包与发版

- 打包规则只在 `.ci/build_zip.py` 维护：`zip.sh` 与 `.github/workflows/main.yml` 都调用它。
- 版本号只改 `module.prop`（`version` / `versionCode`）；`update.json` 是发版信号，
  只在 tag 触发的 workflow 中自动生成并推回 main，**日常禁止手改**。
- 发版唯一动作 = 打 `v*` tag；`workflow_dispatch` 只跑打包自检，不发布。

## 7. 新增一个包禁用项的流程

1. `lib/common.sh`：键加入 `ALL_KEYS`（多包功能加 `KEEP_KEYS`）。
2. `webroot/assets/features.js`：新增功能项（`pkgs/subNames/subDescs/subDetails/checkCmd/verifyCmd`）。
3. `service.sh`：表驱动项加 `PKG_TABLE` 行；特殊逻辑才写独立块（并加 `LATE_LOAD_ROOT` 门控如涉及持久化）。
4. `uninstall.sh`：包名加入 `ALL_PKGS`。
5. `spec/features.json`：同步登记（`.ci/check_spec.js` 会对拍）。
6. 跑全部门禁（见第 5 节）。

## 8. 已知未验证项

- late-load（临时 root）真机门控：仅有离线沙箱模拟，未在临时 root 真机实测。
- KSU WebView 对 ES module 的支持未测；WebUI 资源一律使用普通 `<script src>`，不使用 ESM。
- workflow 调用 `build_zip.py` 后的打包产物需一次 `workflow_dispatch` 实测（不外发）。
