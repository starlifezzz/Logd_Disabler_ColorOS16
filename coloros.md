# ColorOS16 避坑铁律与事故记录

> 本文每一条都是实机踩出来的。**违反过的后果见原文，2026-10-02 差点变砖。**

---

## 🚨 P0 铁律：系统包只能 `pm disable-user`，绝不能 `pm uninstall`

### 事故经过（2026-10-02）
- 按教程手动执行 `pm uninstall --user 0 com.oplus.thirdkit`（以为只是"禁用"）
- **连续不开机**：00:34、00:36 两次卡死，PMS 75 秒等不到（`service check: not found`），
  system_server 崩溃循环，连 DropBox 都没活到写第一条日志
- 抢救：**把所有禁用项删掉、让系统重建包数据库才进得系统**
  （484 个包 firstInstallTime 全部重置为 01:40:31-33，thirdkit 回到已安装态 → 01:40 立刻开机）

### 根因（同机同版本，唯一变量是 disable vs uninstall）
| 操作 | 包状态 | 结果 |
|---|---|---|
| `pm disable-user --user 0` | 仍在 PMS，仅停用 | ✅ 09-29 模块三连开机实证安全 |
| `pm uninstall --user 0`（含 `-k`） | 从 user0 消失 | ❌ ColorOS16 启动早期代码硬依赖其"安装存在" → system_server 起不来 → bootloop |

### 铁律清单
1. **一切"禁用"只允许**：`pm disable-user --user 0 <pkg>`
   （回滚：`pm enable --user 0 <pkg>`，uninstall.sh 自动执行）
2. **所有教程里的 `pm uninstall --user 0 <系统包>` 一律无视**——包括带 `-k` 的：
   `-k` 只保留数据，包照样从 user0 消失，效果与翻车命令完全相同
3. **不可禁黑名单**：`system_server` / `zygote` / `zygote64` / `surfaceflinger` /
   `android.hardware.*` / **`android`** / **`oplus`** /
   `oplus.security.server` / `oplus.sensor`
   （`android` = framework-res 宿主，`oplus` = ColorOS 框架资源包，禁即 bootloop；
   `.ci/audit_module.sh` 已钉死精确包名匹配）
4. **onservices.txt（开机自启表）中的进程一律不禁**
5. 关键词只初筛，最终判定对照 `reference/disabletable.txt` 中文标注

### 抢救手册（本次实证有效）
1. 卡开机 → 删禁用记录让包库重建 → 进系统
2. 重建的后果（要知情）：
   - 所有包 firstInstallTime 重置为重建时刻
     （`dumpsys package <pkg> | grep -i firstInstallTime` 全是今天 = 重建过）
   - 所有 `enabled=2` 禁用态被洗掉（模块 09-29 实禁的 **56 项**系统禁用全丢）
   - **模块配置 `/data/adb/Logd_Disabler_ColorOS16/config.json` 不受影响** →
     重启后 service.sh 自动重放全部禁用。**禁用状态易失、配置持久，模块就靠这个自愈**
   - ota/sau 被洗回启用 + post-fs-data 已把 update_engine bind 成 1 字节哑包 →
     `Failed to find update_engine` 每 2 秒崩（本次 ×20）→
     `pm disable-user --user 0 com.oplus.ota com.oplus.sau` 止血
3. 包库重建副作用：权限/默认态回到出厂一轮，遇到个别应用通知/权限异常重开一下即可

### ✅ 模块内同款雷区（2026-10-02 当日发现、当日已修）
- `service.sh` disable_pkg 曾有 **方法2 fallback = `pm uninstall -k --user 0`**（原 L265-266）——
  与事故命令同族。若某次 `pm disable-user` 瞬时失败走到它、目标恰是启动关键包
  （如遥测组里的 thirdkit）→ 会复刻本次不开机
  - 历史触发：**0 次**（service.log 无任何 uninstall 记录），未流血
  - **已修**：fallback 整段移除，失败直接走 `pm disable --user 0` 全局停用——
    永不做减法（不卸载），只允许停用
  - 【v2.3.19-fix 2026-10-12】**恢复侧 install-existing 也已移除**（原以为"救用户手动卸载的包"，
    实为事故源：见下节误复活记录）。恢复只走 `pm enable`，且按归属基线判定。
- **CI 已补**：`.ci/audit_module.sh` 红线——任何 `*.sh` 出现执行 `pm uninstall`
  （`pm ` / `cmd package ` / 带 `-k` 变体）**或 `install-existing`** 即判红；
  注释行排除，坏样本验证通过

### 🚨 P1 事故：装模块后用户自己卸载的 App 被"复活"（2026-10-12 修复）
- **现象**：用户先用爱玩机卸载 App（子系统/数据基础/互联/乐划等，= `pm uninstall --user 0`），
  安装本模块后这些 App 全部自行回来，且每次开机都重现
- **根因**：恢复路径只认 config 开关，无法区分"本模块禁的包"与"用户自己禁/卸的包"：
  - 可见但被禁用 → 无条件 `pm enable`（覆盖用户自己的禁用）
  - 对 user0 不可见 → `cmd package install-existing`（把用户卸载的包复活）
  - 新装默认 config 全 false → 每次开机全走恢复分支 → 表内每个被卸/禁包每次复活
- **修复**：新增**包归属基线** `pkg_orig_state.txt`（首次触碰前登记真实状态，只记一次）：
  - 禁用：基线非 `enabled`（用户既存状态）→ 不接管、不 disable
  - 恢复：仅 基线=`enabled` 且当前被禁用 → `pm enable`；基线 `disabled/missing` 一律不动
  - 自举 `bootstrap_orig_states` 幂等合并（旧版升级按 config 认领，全新安装按真实状态登记）
  - 三处同源：`service.sh`(disable_pkg/enable_pkg/bootfix) · `uninstall.sh`(按基线回滚) ·
    `webroot/index.html`(onPkgSwitch 恢复只发 pm enable)
- **教训**：模块不得假设"config 就是全部真相"——设备上存在**模块之外的既存状态**
  （用户自己禁/卸的包），必须用"基线"显式区分归属，禁用前先取证。

### keep 白名单语义（WebUI `<key>_keep`，本次实测确认）
- keep = **保留启用**：disable_pkg 跳过该包；若它处于禁用态，还会被**反向 `pm enable` 拉回**
  （service.sh L229-241；09-29 日志 `⏭️ 跳过（WebUI 白名单保留）: com.heytap.mcs` ×2）
- 想让某包被模块**持久禁用** → 必须把它**移出**对应 `_keep`，手动禁一次会在下次开机被拉回

---

## 同日抓到的检查器假 0（写检查器前必读）
- dropbox 文件名是 **epoch 毫秒** → 日期 glob `*26-10-02*` 匹配 0 个 ≠ 零崩溃
  （真实 20 个，内容匹配才拿到）
- 本机 `grep -E` **不认 `\b`** → 眼前明摆着的 `Process: com.oplus.sau` 计数为 0
- **规则：任何"0 命中"结论，先用已知阳性样本验证模式本身有效，再采信**

---

## 事故时间线（2026-10-02）
| 时间 | 事件 |
|---|---|
| 00:34 / 00:36 | 两次卡开机（PMS not found 75s+，system_server 崩溃循环） |
| ~01:39 | 抢救操作（config.json mtime 01:39） |
| 01:40:31-33 | 删禁用项 → 包库重建，thirdkit 回到已安装 → SYSTEM_BOOT 恢复 |
| 01:40-01:43 | 模块处于 KSU disable 态：service/boot-completed 被 skip×3，post-fs-data 照跑 → 半瘫 |
| 01:42:28-01:53:58 | ota/sau `Failed to find update_engine` 崩溃 ×20 |
| 01:44 | 模块在 KSU 管理器重新启用（disable 标记消失） |
| 02:06 | 手动 `pm disable-user` ota+sau 止血（enabled=3，进程清零） |
| 03:47 | 刷入含全部修复的 zip（模块文件 mtime 全 03:47） |
| 03:55:31 | **二次事故开始·开机失败①**（SYSTEM_SERVER 无栈重启，prev pid 3972=全新 system_server） |
| 04:18:34 / 04:33:04 / 04:36:50 / 04:40:59 | 开机失败②③④⑤（均无栈标记，prev pid 全在 4000 段=每次都是整机新开机） |
| 04:42:21 | 开机⑥ → 04:43:31/49、04:44:06 **有栈三连崩**（USER_UNLOCKED→SyncManager→bind masterkey，uptime 69/87/104s 同 boot 累加）→ 整机重启 |
| 04:45:43 | 开机⑦ → 04:46:45/04:47:02 有栈两崩 → 整机重启 |
| 04:47:3x | 开机⑧ → 04:47:50-52 service 执行完毕 → 进桌面（**第 8 次尝试才逃逸**） |
| 10:19-10:41 | 早间复发：10:37:06/10:37:38/10:46:40 有栈三崩（同栈）+ camera provider tombstone |
| 11:18 | 设备侧手写 `[BootFix]` 块植入 service.sh（43428 字节版） |
| 11:21-11:25 | WebUI 白名单三轮试调（5→2→3 包，逐次开机复核行实证）终定 mcs,thirdkit,pantanal.ums → thirdkit 回启用 |
| 11:21-11:36 | 三连开机 BootFix 生效 `[BootFix] ✅`；11:25:47 SYSTEM_RESTART + 11:26:01 一次无栈重启（BootFix 后唯一，原因不明，包已禁不可能是 masterkey） |
| 11:36 | 该次开机 → **至 16:12 重启前零新增崩溃**（其间输密码解锁多次、跑完全套门禁；14:01 复核 dropbox 最新仍是该次 SYSTEM_BOOT，16:19 复核 11:36→16:15 全零） |
| ~12:10 | BootFix 移植回源码（md5 与装机版一致）+ uninstall.sh 补录 masterkey |
| 16:13 | **单变量复测通过**：用户将 thirdkit 移出白名单（回模块默认禁用态），BootFix 钉住万能钥匙 → 开机零崩溃（16:15:54 SYSTEM_BOOT 后 dropbox 零增量）；与 10:46:40 崩（当时 thirdkit 恰在禁用态）合成 **2×2 正交证据：唯一变量=万能钥匙** |

---

## 🚨 P1 事故：SyncManager 绑 WiFi万能钥匙 lite 崩溃循环（2026-10-02 03:55 起，**与 thirdkit 无关**）

### 现象与取证（dropbox 实证，二次深挖 03:55 窗口全量提取）
- **用户体感 = 无限重启不进桌面、输完密码就重启** → 与根因咬合到秒级：
  `USER_UNLOCKED` 广播**只在输完锁屏密码、CE 存储解锁那一瞬间发出**；崩溃 100% 挂在该广播上
- **凌晨至少 8 次开机失败**：03:55/04:18/04:33/04:36/04:41 五条 `SYSTEM_SERVER@` 无栈重启
  （`can not get efficacious log`，prev pid 全在 4000 段=每次整机新开机即崩）+
  04:42 开机三连崩、04:45 开机两连崩（uptime 反推开机时刻逐毫秒重合）→ 04:47 第 8 次才进系统
- **有栈崩溃现存 8 条（11:18 时点统计 9 条，1 条被 dropbox 轮转）同一堆栈、零条提及 thirdkit**：
  `USER_UNLOCKED` 广播 → `SyncManager.sendOnUnsyncableAccount()` →
  bind `com.wifi.masterkey.lite/com.lantern.daemon.farmore.syncnew.AccountSyncV5Service` →
  `SecurityException: Not allowed to bind to service` → system_server 死 → 整机重启 → 再输密码 → 再崩
- 崩溃账号实存：`Account {name=万能钥匙, type=com.wifi.masterkey.lite2.sync.new}`；
  该 app 是 **lantern 保活全家桶**（双进程守护/PersistentService/一堆 wakeup receiver，
  自定义权限 `FARMORE_EXPORT_BROADCAST` 等）——SyncAdapter 是其拉活组件
- 该包 firstInstall/lastUpdate=01:40:33（包库重建同分钟重建态）；在 `services.txt:195`
  但**不在 disabletable** → 模块从未禁过它（service.log 全量零 masterkey 行，BootFix 前）
  → **模块无辜、thirdkit 无辜**（9/8 有栈崩溃零 thirdkit 引用）
- ⚠️ 诚实边界：① 5 条无栈标记没有堆栈，凭时间窗+pid 模式**推定同因**非实证；
  ② "雷何时埋的"无法完全还原（01:40-03:55 的 dropbox 已被轮转，最可能解释是
  01:40 包库重建把该包状态洗活）；③ 5 条无栈里 system_server 死得太快连日志都没写下

### 修复（设备侧手写 `[BootFix]` 块，11:18 植入）
- PMS 就绪即 `pm disable-user` 该包（实测首崩前 ~47s 完成），硬编码、不受 config 开关控制
- 禁用后 SyncAdapter 不再进 SyncManager 枚举 → 不再 bind → 不再崩；
  `package-restrictions.xml` 持久，一次成功永久生效
- 实测四连生效（11:21/11:23/11:25/11:36 日志 `[BootFix] ✅`），此后零崩溃
- ⚠️ 注释声称"uninstall.sh 收录"当时**为假** → 2026-10-02 ~12:10 已补录
  （源码+装机两侧），回滚语义闭环：`pm enable` 或卸载模块会把该包 `pm enable` 恢复——
  **但"恢复"= 把雷重新埋回去**，复发条件与根治路线见下节

### 复活陷阱与根治路线（2026-10-02 14:01 终验）
- **复发条件仍在**：账号 `万能钥匙` 留在系统里；包禁用 → SyncManager 不枚举 → 当前安全。
  任何把它重新启用的动作（手动 `pm enable`、**卸载模块触发 uninstall.sh 恢复清单**）→
  下次输密码解锁可能复刻崩溃循环
- **根治 = 卸载 app 本身**（推荐）：设置 → 应用 → 万能钥匙极速版 → 卸载。
  它是普通第三方 app（`pkgFlags` 无 SYSTEM、codePath=/data/app）→ 卸载**不触 P0 红线**
  （P0 针对"启动依赖其安装存在"的系统包——thirdkit 是、它不是）；
  账号 + 5 个 SyncAdapter 随包消失 → 复发条件归零；
  此后 uninstall.sh ALL_PKGS 恢复清单找不到它 → 自动 SKIPPED，无害
- **毒瘤判定**（行为级实锤、法律级不够——无偷盗/劫持实证）：**5 个 SyncAdapter**
  （正常 app 0-1 个，拿系统同步框架当免费闹钟）+ 双进程守护 `doubleprocess` +
  `abdh/bobm/mcwm/ovdb/qbdm` 混淆唤醒 receiver + 穿山甲/JPush/Mob 夹带；
  来源 `installerPackageName=com.android.vending`（Play 商店安装）、/data/app 目录
  mtime 2026-04-14（至少 4-14 就落盘，非灾难期装入）；实授 22 项权限含 `GET_TASKS`，
  无障碍/通知使用权**未开**（未到劫持层）
- 14:01 终验：包 disabled ✓、相关进程 0、模块 disable 标记无、
  dropbox 最新 = 11:36 SYSTEM_BOOT → **11:36 至 14:01 零新增崩溃**

### 教训
1. **开不了机 ≠ 我们禁的包**：先读 dropbox 堆栈定罪，8/8 有栈崩溃零 thirdkit 引用
2. 第三方 app 的坏 SyncAdapter 能把 system_server 绑崩——**用户应用账号同步是 ColorOS16 盲区**；
   app 只是雷管，炸药桶是系统 SyncManager 自己（bind 异常未被 catch、直接杀 system_server）
3. **取证要把 dropbox 全部标签扫一遍**：同一现场有 `system_server_crash`（有栈）、
   `SYSTEM_SERVER@`（无栈重启标记）、`SYSTEM_BOOT`、`SYSTEM_RESTART` 四种标签——
   第一轮只 grep crash 标签漏掉了 03:55-04:41 的 5 条无栈标记，"4 点前证据已失"结论**是错的**；
   且 dropbox 环形缓冲会被洪峰冲掉 → **事故后取证要趁早**
4. 设备侧手改的修复**必须回流源码**，否则下次打包即丢失（本次已用字节级断言移植：装机=源码+30行块）
5. **门禁"卡死"先查环境、再怀疑代码**：2026-10-02 verify 三次假死 = 息屏冻结
   （连 `sleep 20` 都停 13 分钟）+ FUSE 存储抖动（连读 10 次 index.html 耗时 **6m17s**，
   verify 几百次小读被放大成 5 分钟跑不完）；跑门禁前先 `termux-wake-lock`，
   正常 verify 仅 10-60s；CPU 全程 idle 的"卡死"是存储层，不是死锁

## ColorOS16 后台管控与网络入站实测（2026-10-31）

排查对象：KDE Connect（`org.kde.kdeconnect_tp`，uid 10410）在熄屏/重启后 PC 连不上。
**与本模块无关**（v2.3.21 时代同样不通，且对照机 mi2s / MoKee Android 10 同网络同 PC 正常）。
结论落在 ColorOS 的两套独立机制上，记录于此，避免下次重走弯路。

### 一、`o-kill(N)` 编号（实测）

| 编号 | 后缀（仅 logcat 可见） | 语义 | 实测 |
|---|---|---|---|
| 2 | `with oneclick` | 一键清理 / 内存优化 | 15:00:23 发生，1 秒后自动重启 |
| 35 | `with boot_clear` | **开机批量清扫** | 15:02:19、15:40:39 各一次 |
| 72 | — | **语义未验证** | 11:55:29 出现 |

- `with oneclick` / `with boot_clear` 后缀**只出现在 logcat 的 `am_kill` 行**；
  logd 关掉后只剩 `exit-info` 里的 `o-kill(N)` → **编号对照表是必需品**
- `boot_clear` 是**批量**：15:40:39.128 杀 KDE Connect，.130 杀 uid 10314 等，
  同一时刻多包齐杀，非针对单个 app
- 击杀后约 1 秒 `am_schedule_service_restart` 拉起（FGS `START_STICKY`），
  用户侧表现为**约 30 秒断连窗口**（15:40:39 被杀 → 15:41:11 恢复）

### 二、后台锁定不跨重启（实测）

| 状态 | `oom_score_adj` | AMS 标记 |
|---|---|---|
| 最近任务加锁 | **50** | `fg +50 F/S/FGS`，cpuset/cpu 均 `/foreground` |
| 未加锁 | **200** | `F/S/FGS` |
| **加锁后重启** | **200** | 锁已丢 |

→ 锁定只对**当次开机**有效，**挡不住开机清理**。重启后想让它不被 `boot_clear` 扫掉，
只能靠 FGS 自动重启兜底。

### 三、竞速现象：启动早晚决定死活

| 重启 | KDE Connect 启动时刻 | 结果 |
|---|---|---|
| 15:08 | 开机后 **296 秒** | 晚于 `boot_clear` 窗口 → **躲过**（`exit-info` 无新条目） |
| 15:38 | 开机后 **32 秒** | 撞上 15:40:39 `o-kill(35)` → **被杀** |

**教训：别把"这次没被杀"当"配置生效"** —— 可能只是启动得晚。
判定必须看 `/proc/<pid>/stat` 反算的启动时刻，不能只看"现在活着"。

### 四、网络入站按 UID 过滤（BPF，最隐蔽的一个）

现象：进程活着、`[::]:1716` 状态 `0A`(LISTEN)、uid 正确，但**连手机自己的 loopback 都超时**。

物件：

```
/sys/fs/bpf/prog_oplus-netd_skfilter_accept_wlan_uid                  # 入站 accept 的 UID 过滤程序
/sys/fs/bpf/map_oplus-netd_app_accept_wlan_socket_uid_limit_map       # accept 白名单
/sys/fs/bpf/map_oplus-netd_app_drop_wlan_socket_uid_limit_map         # drop 名单
iptables -S INPUT | grep bpf                                          # 规则挂在 INPUT（IPv4/IPv6 都有）
```

**判定顺序（缺一不可，跳步会误判成"app 没启动"）**：

1. `/proc/net/tcp6` 有 `0A` 且 uid 正确 → 进程与 bind 都正常，别再从"没启动"方向查
2. 手机本机 `nc 127.0.0.1 <port>` **也超时** → 丢包在 socket 层，不是网卡/路由/防火墙
3. root(uid 0) 临时监听任意端口能被外部连 + 系统端口（24021/24022）能连 → **按 UID 过滤**，不是全局封锁
4. `iptables -I INPUT 1 -p tcp --dport <port> -j ACCEPT` **无效** → 确认不在 iptables 层
5. 解药：设置 → 电池 → 应用耗电管理 → 该应用 → **「允许完全后台行为」**
   （实测改完 **5~10 秒内生效，无需重启**；TCP 从 `SYN_RECV` 卡死立刻变 `ESTABLISHED`）

排除项（都试过无效，别重复）：Doze 白名单、`cmd netpolicy add restrict-background-whitelist`、
`fw_dozable`/`fw_standby` 链（不存在）、`dumpsys netd` 里的 `NETWORK` 权限列表
（那是**出站**权限，与入站 accept 白名单是两回事）。

**诚实边界**：设备无 `bpftool`，`cat` 该 pin 文件报 `I/O error`，**读不出 map 内容**；
"该 uid 不在白名单"由命名 + 第 3 步行为推定，**非直接读取**。
**不要把这套机制写进模块**：绕过厂商网络管控、且 ColorOS 会在 app 状态变化时重写 map，不持久。

### 五、logd 关闭时的取证手段（本模块 `disable_logd` 生效时必读）

`logcat -d` 返回 0 行，但**排查不需要为此打开 logd**（关/开都要重启，反而重置现场）。

| 需求 | 命令 | 关键点 |
|---|---|---|
| 进程死亡原因 + 时刻（**首选**） | `dumpsys activity exit-info <pkg>` | `#0` 最新；含 `reason=13 (OTHER KILLS BY SYSTEM)`、`description=o-kill(35)`、`FORCE STOP` |
| 存活与优先级 | `cat /proc/<pid>/oom_score_adj`；`dumpsys activity processes \| grep -A3 <pkg>` | `200`=普通 FGS `50`=已加锁 |
| 启动时刻（判是否被杀后重启） | `/proc/<pid>/stat` 第 22 列 ÷ `CLK_TCK`(100)，与 `/proc/uptime` 相减 | PID 变了 + 启动时刻后移 = 中途死过 |
| 端口 | `grep -i :<hex端口> /proc/net/tcp6` | `0A`=LISTEN `01`=ESTABLISHED `06`=TIME_WAIT |
| 接口使用时间戳 | `cmd appops get <pkg> <OP>` | 例 `WRITE_CLIPBOARD: allow; time=+4s ago` 证明写入发生过（读不到内容） |
| 服务/屏幕/Doze | `getprop init.svc.<name>`、`dumpsys power`、`dumpsys deviceidle` | |
| 崩溃/重启标记 | `/data/system/dropbox/`（`SYSTEM_BOOT@<epoch_ms>`） | 文件名是 **epoch 毫秒**，别按日期 glob |

**exit-info 边界**：`Last Timestamp of Persistence Into Persistent Storage` 是落盘时刻，
之后的条目只在内存里，**重启即丢**。取证要趁早；判断"零击杀"前先看 `#0` 时间戳。

**logcat 唯一不可替代的场景**：需要毫秒级先后顺序。

### 六、环形缓冲的坑（本次实踩）

logd 默认 events 缓冲 **64 KiB**，重启后 5 分钟就可能被冲掉：
15:08 开机，15:13:30 缓冲起点已滚到 15:13:30 —— **15:09~15:13 的 `boot_clear` 窗口整段丢失**。
当时差点据此得出"本次零击杀"的错误结论，实际是**证据不存在 ≠ 事件未发生**。

→ 要抓开机清理，必须在**开机后 60 秒内**连上 adb 持续抓，或直接用 `exit-info`（持久化）。

### 七、bind 源文件不能 mv：EBUSY 被 `2>/dev/null` 吞掉 → 功能静默空转（2026-10-31 修复）

**这是本项目踩过的最隐蔽的一类 bug：代码语法没错、门禁全绿、日志还打「✅ 已生效」，
但核心逻辑整整空转了 11 次开机。**

#### 现象

`hosts.cloud` 里本模块的标记段累积到 **13 段重复**（241804 行），每开机固定 +7 行：

| 开机时刻 | 日志行 |
|---|---|
| 13:50:07 | `hosts 共 241769 行` |
| 14:10:55 | `hosts 共 241776 行` |
| 14:30:32 | `hosts 共 241783 行` |
| 14:59:45 | `hosts 共 241790 行` |
| 15:08:51 | `hosts 共 241797 行` |
| 15:38:04 | `hosts 共 241804 行` |

11 段 × 7 行 = 77 行，正好等于 241804 − 241727。

#### 根因（实锤）

`cloud_hosts_apply` 的落盘步骤是「`sed` 剥掉旧标记段 → `mv` 覆盖 `hosts.cloud` → `>>` 追加新段」。
但 `hosts.cloud` **一旦成为 bind 挂载的源文件**，`mv` 就被内核拒绝：

```sh
$ mv -f /data/adb/logd_disabler/probe.chk /data/adb/logd_disabler/hosts.cloud
mv: bad '/data/adb/logd_disabler/probe.chk': Device or resource busy
$ echo $?
1
```

而代码写的是 `mv -f ... 2>/dev/null` —— **错误被吞掉，`mv` 失败后脚本继续执行**：

- 「剥离旧段」的结果（临时文件）没被搬过去 → **剥离永久失效**
- 紧接着的 `>>` 追加照常执行 → 每次 apply 净增 7 行
- 最后的 `cloud_hosts_active`（`grep 标记段`）当然命中 → 日志打「✅ 已生效」

#### 连带发现：本模块文件与 bindhosts 是同一个 inode

```
stat: /data/adb/logd_disabler/hosts.cloud               dev=65101 inode=568928
stat: /data/adb/modules/bindhosts/system/etc/hosts      dev=65101 inode=568928
```

`/proc/mounts` 里 bindhosts 的 hosts 路径本身也是挂载点，谁挂谁**未验证**。
后果：本模块写一次，bindhosts 视图同步变，反之亦然。

#### 影响分级（诚实）

| 维度 | 影响 |
|---|---|
| DNS 解析 | **无影响** —— 重复的是同样 5 个域名，解析结果一致 |
| 开关语义 | **有影响** —— 只关 `block_scene_hosts` 时旧域名剥不掉，必须重启才生效 |
| 挂载层 | **有影响** —— 每次 apply 多挂一层，实测叠到 9 层（重启清零） |
| 开机/系统稳定性 | 无影响 |

#### 修复

1. 先把「最终内容」完整算进临时文件，再做**幂等短路**：`cmp -s tmp /system/etc/hosts` 相同则跳过挂载
2. 落盘：`mv` 优先（原子）；**失败则 `cat tmp > file` 原地覆盖同一 inode**（挂载视图立即同步，不触发 EBUSY）
3. 两条路径都失败 → 写日志 + `return 1`，不再静默
4. `localhost` 安全闸提前到落盘之前（防空 hosts 断解析）

#### 验证（修复后 17:11 开机实测）

```
标记段      13 段 → 1 段
行数        241818 → 241734，不再递增
挂载层      9 → 2
日志        17:11:15 [CloudHosts] 内容已是最新，跳过重复挂载
开机复核    标记段在位（5 条 0.0.0.0）      ← 修前是 55 条
开关语义    临时关 block_scene_hosts → 域名 5→3 且段数仍 1（旧版必须重启才生效）
DNS         localhost / 被拦域名→127.0.0.1 / 正常域名解析 全部正常
```

#### 教训（写挂载类逻辑前必读）

1. **`mv` / `rm` 打在 bind 挂载的源文件上会 EBUSY**；要么原地覆盖（同一 inode），要么先 `umount` 自己的层
2. **`2>/dev/null` + 不管返回值 = fail-open**。凡是「重命名/删除/挂载」这类可能失败的动作，
   必须 `if ! cmd; then 兜底或报错; fi`，**不许靠 `2>/dev/null` 让错误消失**
3. **「✅ 已生效」的判据不能只看「标记段在不在」** —— 追加也能让标记段存在。
   要判「内容是不是恰好一份」，得比对完整内容（`cmp`）而不是 `grep -c`（`grep -c` 还能给出 11）
4. **环形日志里「行数递增」是最强的 bug 指纹**：正常幂等操作的行数应该稳定，
   一旦出现 +7 / +N 的等差递增，几乎必然是「剥离失败 + 追加成功」
5. 同一个坑的变体：`sed -i`（内部就是 rename）同样会在 bind 源上失败，本项目统一改用
   `sed ... > tmp` + `cat tmp > file`

---

## 云控 hosts 三重失效：cron 覆盖 / 挂载传播 / SELinux 标签（2026-11-01）

上一节的修复（幂等 + 原地覆盖）让「每次 apply 净增 7 行」的问题消失，但真机 19 小时长跑后
发现**域名拦截仍然静默失效**：`hosts.cloud` 标记段 0 段 0 域名、`sms.ads.heytapmobi.com`
解析回真实 IP `111.206.136.11`。逐层挖出三个独立根因，全部实证。

### 根因一：bindhosts 每天 10:00 的 cron 会重写它自己的 hosts

```
hosts.cloud  mtime=2026-11-01 10:00:03  size=7005625  inode=568928
尾部内容     # bindhosts v215
crontab      0 10 * * * sh /data/adb/modules/bindhosts/bindhosts.sh --force-update
```

`bindhosts.sh --force-update` 重新生成 `$MODDIR/system/etc/hosts`（7 MB 广告拦截列表），
**把本模块写在同一个 inode 里的标记段整段覆盖掉**。所以不是「我们没写进去」，而是「写进去了，
被别人按天擦掉」。

### 根因二：`/data` 是 shared peer group，挂载会互相复制

```
372  55  254:77 /adb/logd_disabler/hosts.cloud            /system/etc/hosts              shared:60
606  372 254:77 /adb/modules/bindhosts/system/etc/hosts   /system/etc/hosts              shared:60
636  206 254:77 /adb/modules/bindhosts/system/etc/hosts   /data/adb/logd_disabler/hosts.cloud  shared:60
```

- `mount 636` 的语义是：**bindhosts 把它的 hosts bind 到了本模块的 `hosts.cloud` 路径上**
- 起因是 `/data`（id=206）本身 `shared:60`，任何「源在 `/data` 下」的 bind 都继承该组；
  在其上再挂载会按「同一相对路径」复制到其它成员 → 三个路径互为 peer
- 实测：挂载 `.own` 后 inode 同时变成 `1358455`（三处一致），随后 cron 一跑三处标记段全没
- **toybox `mount` 不支持 `--make-private`**：`mount --make-private /system/etc/hosts` 会把参数
  当未知选项去读 `/etc/fstab`，报 `bad /etc/fstab` 且 **rc=0（假成功）**
- 可行的断开方式：`umount` 掉挂在本模块路径上的影子层。实测卸掉后，在 `/system/etc/hosts`
  挂探针文件不再传播到 bindhosts 路径（`peer2.sh`：探针 inode 1358733 未扩散）

⚠️ `umount` 本身也**会传播**：卸 `hosts.cloud` 的影子层会连带移除 `/system/etc/hosts`
上对应的 bindhosts 层（实测 3 层 → 1 层）。这不是 bug，是必须利用/防范的特性。

### 根因三（最致命）：`/data/adb` 下文件的 SELinux 标签让整个 hosts 被忽略

```
-rw-r--r-- 1 root root u:object_r:adb_data_file:s0  341  /system/etc/hosts   ← 源文件在 /data/adb 下
$ chcon u:object_r:system_file:s0 /data/adb/logd_disabler/hosts.cloud
$ ping -c1 sms.ads.heytapmobi.com
PING sms.ads.heytapmobi.com (127.0.0.1)     ← 立即生效
```

- 内容完全正确（5 条 `0.0.0.0` 都在），但普通 app 读不到 `adb_data_file` → **解析器直接忽略整份 hosts**
- 判定陷阱：`ping` 已知域名可能命中缓存；要用**从未解析过的域名**做探针，
  实测探针返回 `unknown host` = 解析器没读 hosts（不是缓存问题）
- **含义**：此前能用，只是因为顶层恰好是 bindhosts 的 `system_file` 文件。
  **没装 bindhosts 的用户，云控拦截一直是无效的** —— 这是长期存在的严重缺陷

### 修复过程中新踩的两个坑（都已修）

1. **`mv` 换掉 inode → 挂载根变 `//deleted` → 之后所有 bind 报 ENOENT**
   ```
   mountinfo: 372 55 254:77 /adb/logd_disabler/hosts.cloud//deleted  /system/etc/hosts
   mount -o bind /data/adb/logd_disabler/hosts.cloud /system/etc/hosts
   mount: ...: No such file or directory     ← 源和目标都存在，仍失败
   ```
   原因：`mv` = 建新 inode + 改名，旧 bind 仍引用已删除 inode；挂载传播到 `//deleted` 路径失败。
   → 落盘**一律 `cat tmp > file` 原地覆盖**，永不用 `mv`
2. **先 unshadow 再读 = 丢掉用户基线**
   先卸影子层会（经传播）连带移除 `/system/etc/hosts` 上的 bindhosts 层，
   于是读到的只是本模块自己的 341 字节旧文件 → **241727 行广告拦截基线被整份丢弃**。
   → 顺序必须是**先读生效 hosts、再断传播**

### 最终修复清单（`cloud_hosts.sh`）

| 步骤 | 做法 | 防的是 |
|---|---|---|
| ① 读 | `sed` 剥旧标记段，读的是**当前生效** `/system/etc/hosts` | 丢基线 |
| ② 断传播 | `cloud_hosts_unshadow`：卸掉挂在本模块路径上的影子层 | 写进对方文件 |
| ③ 清残 | `cloud_hosts_drop_stale`：卸掉 root 以 `//deleted` 结尾的层 | 后续 mount ENOENT |
| ④ 选目标 | 仍被覆盖 → 私有副本 `hosts.cloud.own` | 卸不掉时的兜底 |
| ⑤ 落盘 | `cat tmp > file`（原地覆盖，保 inode） | `//deleted` 挂载根 |
| ⑥ 打标 | `chcon u:object_r:system_file:s0` + 标签校验 | app 读不到 hosts |
| ⑦ 挂载 | `mount -o bind` | — |
| ⑧ 判活 | **生效层 inode == 源文件 inode** 且标记段在位 | 只看标记段的假绿 |
| ⑨ 幂等 | 同上条件成立则跳过，不再叠层 | 挂载层膨胀 |

### 验证（2026-11-01 12:44 真机开机后实测）

```
代码        cloud_hosts.sh 240 行 md5=6a06e2165e5ab250b74a998ff1a57479
hosts       241734 行  标记段=1  域名=5  标签=u:object_r:system_file:s0  层=2
//deleted   0 个
DNS         sms.ads / htms → 127.0.0.1    www.baidu.com 正常
cron 验收   手动跑 bindhosts --force-update 后：标记段仍 1、241734 行、域名 5、DNS 仍 127.0.0.1
            bindhosts/hosts 里标记段=0（证明没写进对方文件）
核心运行态  logd=stopped  mediametrics=running(18568)  config 41 键  WiFi/蓝牙/音频正常
```

### 教训

1. **别假设「文件内容对 = 功能生效」**：SELinux 标签能让整份文件被忽略，权限位看着全对
2. **`/data` 是 shared peer group**：源在 `/data` 下的 bind 会与其它挂载互相复制，
   `umount` 也会传播；断开链路只能卸影子层（toybox 无 `--make-private`）
3. **`mv` 永远不要用在可能被 bind 引用的文件上**：换 inode 会留下 `//deleted` 挂载根
4. **依赖顺序就是正确性**：「先读后断」与「先断后读」结果差 7 MB 数据
5. **第三方模块的定时任务要当环境事实对待**：每天 10:00 的一次 cron 足以让功能静默失效，
   验证不能只看「刚装完那一刻」

---

## 事故：测试脚本切片越界 → 在真机上执行了大半截 `service.sh`（2026-11-16）

### 现象

为验证「`bootfix_masterkey` 关掉后 `service.sh` 是否真的不碰该包」，写了个 harness：
从已装 `service.sh` 里切出 bootfix 那一段，配假 config 执行。切片用「小节标题含 `1.`」判定结束位置。
实际切出 **248 行**，以 root（`u:r:ksu:s0`）在真机跑完，其中包含
`service.sh` 第 152-154 行的 `( sleep 8; cloud_hosts_apply ) &`。

结果：`/system/etc/hosts` 上叠出第二层 bind（`mntid=606 parent=372` 压在 `mntid=372 parent=55` 之上，
两层 `root` 都是 `/adb/logd_disabler/hosts.cloud`）。

### 影响（诚实分级）

- **功能无差异**：两层指向同一个文件 `hosts.cloud`（mtime 20:45:33 未被改写，标记段内 101 个域名不变），
  解析行为完全相同。
- **真实风险在卸载**：`uninstall.sh` 只卸一层 → 卸完仍有一层残留，域名拦截会残留到下次重启。
- **包状态未变**：116 个已禁用包与测试前快照 `comm -3` 为空。原因是 harness 缺桩函数
  （`pkg_live_state` / `record_orig` / `bootstrap_orig_states` 报 not found），各分支全走了 `⏭️ 跳过`。
- **诚实边界**：无法证明那一分钟内没有 disable→enable 的瞬时写；只能说最终集合一致，
  且 `package-restrictions.xml` 的写是幂等的。

### 复原与验证

```
umount /system/etc/hosts                 → rc=0
挂载层数                                 1（mntid=372）
顶层 inode                               1358820 == /data/adb/logd_disabler/hosts.cloud 的 inode
标记段 / 域名                            起止各 1 / 101 个
hosts.cloud mtime                        2026-11-16 20:45:33（未被改写）
已禁用包                                 116，与快照 comm 空
温控 disabled zone / mediametrics       31 / running(18568, mtime 2026-01-09)
logd / update_engine                     stopped(二进制 size=1) / stopped
config.json md5                          b25ec8f2…（与快照一致）
pkg_orig_state.txt                       74 行，mtime 2026-10-18
重复挂载目标                             仅 /linkerconfig（系统自带）
```

修正后的 harness 加了三道护栏，任一不满足即拒绝运行：
① 从 `BOOTFIX_PKG=` 向上找 `if`、按 `if/fi` 配平切片（不靠行号、不靠子串）；
② 块必须 ≤ 40 行且含 `BOOTFIX_PKG` 与 `is_off`；
③ 块内不得出现 `mount` / `setprop` / `pkill` / `stop` / `cloud_hosts` / `ALL_KEYS` / `disable_pkg` / `kill_pkg_procs`。
另外 `pm` / `am` 全部替换为只打印的桩——即使前三条失效也动不了真机。

护栏的失败路径已演示：改前那一版切出 248 行、含 `pkill` 与 `disable_pkg` → 直接 `FATAL` + `rc=1`，
一行命令都没执行。改后切出 21 行（第 334-354 行），三个样本结果正确：

| 样本 | 输出 |
|---|---|
| `bootfix_masterkey: false` | `[BootFix] 开关 bootfix_masterkey=false（用户已在 WebUI 关闭）→ 不碰 com.wifi.masterkey.lite` |
| 键缺失 | `[BootFix] ... 不在包列表（已禁用/卸载或不存在），无需处理` |
| 真机 config（键=true） | 同「键缺失」 |

### 教训

1. **「抽一段代码出来测试」= 执行那段代码**。`service.sh` 是有副作用的脚本，抽片段等于在真机上跑片段，
   哪怕你只想看一个 `if`。要么整脚本在桩环境里跑（所有外部命令换成打印），要么别跑。
2. **结构性判断禁用子串匹配**：`'1.' in s` 会被 `11.`、`0.1` 命中。切片只能靠**配平**（`if/fi`、`{}`）
   或**精确整行常量**，并断言切出长度合理。
3. **护栏要能证明自己会拦**：本次第一版 harness 写完就跑了，没做失败路径演示；第二版先确认
   「喂越界切片 → FATAL + 非零退出」才敢用。检查类工具的绿灯在演示失败路径前不算证据。
4. **事故后先量变化，再谈影响**：先比包集合、挂载层数、inode、mtime（都是可枚举的硬指标），
   再说「有没有危害」。凭「感觉没变」不算。
5. **挂载复原的验收标准是 inode 一致**，不是「内容看起来对」——内容对但生效层是别人的文件照样算没复原。

---

## 检查器陷阱：`raw.githubusercontent.com` 缓存让「已收录」被读成「未同步」（2026-11-16）

### 现象

本模块 2026-11-16 20:49:48 审核通过（`status: listed`）。但同一时刻读
`https://raw.githubusercontent.com/KernelSU-Modules/repo/main/status.json` 得到：

```
maxVersionCode: null      stable: null      lastSuccessAt: null
```

与 `sources.lock.json` 的 `maxVersionCode: 62` / `health.lastSuccessAt: 2026-11-16T12:50:15Z` 直接矛盾。
若只看 raw 这一份，会得出错误结论「审核过了但同步没跑、客户端还看不到」。

### 根因

`raw.githubusercontent.com` 走 Fastly 缓存，**加 `?cb=<epoch>` 也不保证能破**（实测未破）。
换 `https://cdn.jsdelivr.net/gh/KernelSU-Modules/repo@main/status.json` 取到的是真值：

```
health: ok    lastSuccessAt: 2026-11-16T12:50:15.693Z
maxVersionCode: 62    stable: {tag: v2.3.29, versionCode: 62, publishedAt: 2026-11-16T12:37:00Z}
```

### 正确的取证顺序（本模块已实测）

| 顺序 | 来源 | 能回答什么 |
|---|---|---|
| ① | 数据仓库 `modules/<id>.yaml` | `status: listed` / `review.decision: approved` / 审核人与时间 |
| ② | `sources.lock.json` → `modules.<id>` | `maxVersionCode`、`health.lastSuccessAt`、**资产 sha256 digest**（最全，且是给客户端用的锁文件） |
| ③ | `status.json`（**必须经 jsDelivr 或 API**） | 站点健康态、`stable` 版本 |
| ④ | 站点详情页 + 首页索引 | 用户实际看到的版本与 Download 链接 |

三方交叉验证的锚点是 **sha256**：`sources.lock.json` 的 digest、详情页显示的 sha256、
本地对下载资产实测的 sha256 必须三者相同。本次三者均为
`4ebad2ba0dec00bbbe3217ce4cb34c073734def5600732b8944b781982733ead`，才敢下「已收录且资产一致」的结论。

### 教训

1. **同一 URL 读到旧值 ≠ 数据不存在**：与「0 命中先证明模式有效」同源。任何「没有 / 未同步 / 未收录」
   的结论，换通道（jsDelivr / API / 站点页面）复验一次再下。
2. **CDN 缓存是有状态的**：讲不出「我用了哪条通道」的读数，不能当证据写进结论。
3. **锁文件优先于状态文件**：`sources.lock.json` 才是客户端取版本与摘要的依据，`status.json` 只是展示层。

---

## 去温控实测：真正降频的是 Oplus 档位表，不是 `/sys/class/thermal`（2026-12-13）

### 现象

旧版「去温控」做的是 `/sys/class/thermal` 那一路：白名单 zone 置 `disabled`（Ace5 实测 31 个）、
`cooling_device*/cur_state` 清零、`persist.sys.oiface.enable=0`。三项全开、重启、8×`yes` 满载复现：

```
皮肤 53°C  →  policy0/2/5/7 = 1920/2438/2438/1939MHz     （= 档位表 thermal_cpulevel 的 L2）
```

即**开关是开的、自查看起来是绿的、频率照样被掐**。静止态完全看不出来（那时本来就在满频），
只在持续满载十几秒后才现形。

### 取证：按顺序排掉三层

| 层 | 检查 | 结果 |
|---|---|---|
| 内核 thermal framework | `for c in /sys/class/thermal/cooling_device*; do readlink -f "$c/device"; done` | **0 条**指向 `cpufreq/cpu*`：CPU/GPU 频点从未被注册成 cooling device |
| thermal-engine | 是否持有规则文件、`cur_state` 写句柄 | 无规则句柄；无进程对 `cur_state` 持写 fd |
| 用户态直接改频 | 遍历 `/proc/*/fd` 找 `scaling_max_freq` 写句柄 | 0 个 |

三层都空 → 降频既不是内核 thermal framework 干的，也不是某个进程直接写 sysfs。继续往上，落在
**`/odm/etc/temperature_profile/sys_thermal_control_config.xml`**（root:root 644、102960 B、
`u:object_r:vendor_configs_file:s0`）：

- `thermal_cpulevel`（level 0–4）：每档一张 `boostCeiling` / 频率表；
- `thermal_gpulevel`：GPU 档位；
- `globalPolicy`：654 条 `gear_config`（温度档 1–19，每档给出 `cpu` / `gpu` / `restrict` / `charge` /
  `brightness` / `modem` / `disFlashlight` / `disCamera` / `stopCameraVideo` 的档位索引）；
- `specificScene`：291 条同结构 `gear_config`（微信 / QQ 等场景各一套）。

链路：`com.oplus.battery` 读这张表 → Oplus 性能 HAL → `vendor.qti.hardware.limits` 把 `cpulevel`
的频率上限写进 `policy*/scaling_max_freq`。读表是 **open-read-close、不留持久 fd**，所以改表只有两条
生效路径：开机早期就挂好，或者事后重启 `com.oplus.battery`。

### 做法（`post-fs-data.sh` 档③）

1. 开机（`post-fs-data`，本机实测 **+8s**，早于系统服务）读原表，awk 生成中和副本：
   **所有** `gear_config` 块（`globalPolicy` + `specificScene`）中 `tempGear <= 9` 的
   `cpu` / `gpu` 改成 `-1`，其余字段与 `tempGear >= 10` 的行**逐字节不动**；
2. 校验：`gear_config` 条数一致、`</specificScene>` 闭合在位、`cpu="-1"` 条数符合预期；
3. 按原文件 SELinux 上下文 `chcon` 后 `mount -o bind` 覆盖——**不写 `/odm`**，卸载/关开关即还原；
4. 把挂载时刻（uptime 秒）写进 `/data/adb/logd_disabler/thermal_bind_at`；`boot-completed.sh` 只在
   「`com.oplus.battery` 启动时刻早于挂载时刻」时才 `kill -9` 它一次，令其重读中和表
   （时序正确时**完全不动作**，不是每次开机盲杀）。

只改 `cpu` / `gpu` 两个字段是有意的：`restrict` / `charge` / `brightness` / `modem` / `disCamera`
全部保留，所以 gear 8 起的充电限流、降亮度、限 modem、禁手电 / 摄像头照旧生效。

### 实测数据（Ace5 / ColorOS16，8×`yes`，`policy0/2/5/7` 每 5s 采样）

| 档位表 | 皮肤峰值 | cpuss-3 峰值 | 命中 L2/L3 档值（1920/2438/1939/2323/1708/1689/2131） |
|---|---|---|---|
| 原厂表 | 54.4°C | 87.6°C | **104**（皮肤 53°C 起锁 `1920/2438/2438/1939`） |
| 中和 `≤7`，仅 `globalPolicy` | 53.0 / 54.4°C | 87.2 / 87.6°C | 0 |
| 中和 `≤7`，全块 | 56.6°C | 87.6°C | **27**（第 48 个采样、皮肤 56.4°C 时进 gear 8 掉 L2） |
| 中和 `≤9`，全块（现默认） | 54.5°C（8 分钟、96 采样） | 86.4°C | **0** |

**结论：决定掉不掉频的是「中和到第几档」，不是「中和了几个块」。** 扩域到 `specificScene` 只是
把场景表这一漏洞补上（`cpu="-1"` 193 → 283 条），在这个温区没有带来可测改善；真正把 56.4°C
那个触发点移走的是 N=7 → N=9（`cpu="-1"` → 380 条）。N=9 环境不够热，8 分钟只到 54.5°C 就热平衡，
`tempGear >= 10` 的触发温度**没测到**。

### 残余：`2572/2572/2169` 平台期与本项无关

满载起手的 20~90 秒，gold / titanium / prime 常停在 `2572/2572/2169MHz`，之后自行放开到满频。三条证据：

1. **原厂表同样出现**：未做任何中和的那一轮，前 6 个采样就是 `2265/2572/2572/2169`；
2. 估值对得上：这三个值正是 `thermal_cpulevel` 的 `boostCeiling`（gold / titanium `2572800`、prime `2169600`）；
3. 全档中和（N=19）后平台期**依然存在**，只是放开时刻 run-to-run 波动（三次探测 18s ~ 60s 不等）。

**诚实边界**：值完全一致只能证明「与 `boostCeiling` 相符」，**没有抓到写 `scaling_max_freq` 的进程**，
归属属推断。别把它当成「档位表没中和干净」去改代码——改不动，也和掉频无关。

### 三个踩过的坑

1. **`/proc/mounts` 看不到 bind**：KSU 的 magic mount 只体现在 `/proc/self/mountinfo` 与 `mount` 输出里，
   `grep -c … /proc/mounts` 恒为 0。判据因此改成 **md5 内容比对**（原表 vs 中和副本），
   这样还能识别「挂上了但副本过期」（上次开机残留、本次生成失败、档位改了但没重新生成）。
2. **只中和 `globalPolicy` 不够**：`specificScene` 里微信 / QQ 等场景在 `tempGear <= 7` 也写 `cpu=3/5`，
   只改通用表的话切到这些场景照样降频。
3. **toybox `grep` 不认 `\|`**：`grep 'a\|b'` 静默 0 命中，白查半天；分开 grep 或改用 `-e`。

### 教训

1. **改 sysfs 没效果时，先证明「谁在写这个值」**。本次若不是先确认 cooling device 绑定数为 0、
   `cur_state` 与 `scaling_max_freq` 都无写句柄，就会一直困在 `/sys/class/thermal` 里加开关。
2. **厂商配置表要先问「谁读它、读几次」**：`open-read-close` 读法决定了唯一可行做法是「开机早期挂
   中和副本」，也决定了 WebUI 改完必须重启才生效。
3. **「开关开着但没效果」= 判据错，不是功能没用**。旧判据只证明「zone 被 disable 了」，
   完全没覆盖真正下发降频的那条路径——绿的自查给了假的安心。
