# ColorOS 优化模块

> 面向 ColorOS 全机型的 KernelSU 模块 —— 日志、广告、OTA、冗余服务，图形界面点点开关就能关。

**作者酷安主页：** [依然爱你](https://www.coolapk.com/u/372022)

![KernelSU](https://img.shields.io/badge/KernelSU-Compatible-green?logo=android)
![ColorOS](https://img.shields.io/badge/ColorOS-optimize-blue)
![License](https://img.shields.io/badge/license-CC%20BY--NC--ND%204.0-blue)

## 这是什么

专为 ColorOS 写的系统优化模块。装好后在 **KernelSU 管理器里直接打开图形界面**，想开就开、想关就关，不用碰任何配置文件。

配置存在模块外（**覆盖升级不丢设置**）；所有改动都是"软"的（挂载 + 禁用命令）；界面与资源全部内置，**不联网、不依赖 CDN**。

## ⛔ 禁止混用

**本模块严禁与其它「系统优化 / 去温控 / 广告拦截 / hosts 拦截 / 深度精简」类模块或工具混用。**

- 装一堆同类模块再来比对开关、判断是谁的问题，归属无法界定；
- 混用后出现的任何异常（负一屏 / 桌面 / 锁屏组件加载失败、功能缺失、耗电、发热、开机异常等），**后果自负，不作为本项目 Issue 受理**；
- 真要排查：先把其它模块全部卸载并重启，只有**仅装本模块**仍能复现的问题，才归本项目处理。

已知典型误判：**负一屏 / 桌面 / 锁屏组件一直转圈或全部消失**，是快应用引擎 `com.nearme.instant.platform` 被禁用导致，本模块从未触碰该包（`service.log` 零命中、归属基线无记录），卸载本模块也不会还原它。

## 功能说明

开关覆盖范围：

- **核心**：logd 日志禁用、OTA 拦截、系统广告与数据收集屏蔽、开机崩溃修复
- **网络**：云控域名拦截、场景卡片域名、第三方 SDK 遥测域名（走 hosts 合并覆盖，不依赖 bindhosts）
- **性能**：内存 / IO 调优、内核参数、冗余进程清理
- **可选服务**：健康、钱包、备份、游戏空间、锁屏杂志、语音助手、AI 助手、多媒体……（共 38 项开关 = 36 个单项 + 2 个分组总开关）
- **不会碰的**：WiFi、蓝牙、音频、相机、传感器等核心功能，模块自动跳过，不会误伤

> 禁用某个服务 = 对应功能停用（比如关了健康服务就不同步健康数据），详情页里都写了，按需取舍。

<p align="center">
  <img src=".github/screenshot-boot.png" width="300" alt="启动自检界面">
  <br>
  <sub>打开界面时的启动自检（CRT 主题，可跳过）</sub>
</p>

<p align="center">
  <img src=".github/screenshot.png" width="360" alt="WebUI 界面">
  <br>
  <sub>界面 · 系统控制与日志</sub>
</p>

## 快速开始

1. KernelSU 管理器 → 模块 → 安装本模块 zip（Releases 里的 `Logd_Disabler_ColorOS16-<versionCode>-<version>.zip`）→ **重启**
2. 管理器里点「ColorOS 优化」打开界面
3. 按需开关 → **再重启一次**，设置全部生效

装完不想折腾？默认配置开箱即用。

> **从 v2.3.32 升级**：该版曾把模块 id 改为 `coloros_optimize`（官方收录要求 id 与注册 ID 一致，已回退）。
> 装本版后管理器里会同时出现 `coloros_optimize` 与 `Logd_Disabler_ColorOS16` 两个条目：重启一次，
> 确认新版生效后**卸载旧的 `coloros_optimize` 条目**再重启。配置目录 `/data/adb/coloros_optimize`
> 两版共用，开关设置不会丢。
>
> 安装时会自动把旧模块的 `uninstall.sh` 替换为安全存根：旧脚本原本会 `rm -rf` 这个共用配置目录
> 并删除包归属基线，直接卸载会清空全部开关设置（v2.3.33 实测事故，120 个禁用包被恢复到 67 个）。

## 恢复与排错

```text
配置  /data/adb/coloros_optimize/config.json   # 模块外目录，升级不覆盖；只由 WebUI 写入，勿手改
日志  /data/adb/logd_disabler/service.log             # 界面「日志」页可直接看
      /data/adb/logd_disabler/post-fs-data.log
```

| 情况 | 怎么办 |
| :--- | :--- |
| 想恢复原样 | 界面里把开关全关 + 重启；或**卸载模块 + 重启**，本模块做过的改动全部回滚（hosts 挂载层在重启时清掉）。⚠️ 你自己或其它工具改过的状态不在还原范围 |
| 改了没生效 | 改完开关要**重启**才生效 |
| 想重置配置 | 界面里全关；或**删掉** `config.json` 后重启（脚本会生成全关闭的默认配置）。⚠️ **不要手改** `config.json`：脚本按 `"key": true` 逐键匹配，写错一处即被当成关；若把文件改坏（丢掉 `version` 键或格式无法解析），下次开机会走「全部关闭」兜底分支，**已禁用的包会被全量恢复** |
| 出问题了 | 先看界面「日志」页，再提 [Issue](https://github.com/starlifezzz/Logd_Disabler_ColorOS16/issues) |

## 兼容性

- **适配范围**：ColorOS 全机型（一加 / OPPO 的 Ace、数字、Find、Reno 等系列）
- **主力实测**：一加 Ace5（PKG110，ColorOS 16.0.3.500 CN01）
- 其余机型走同一套包名与路径，理论通用；**未逐机型验证**，遇到差异请附日志反馈
- **ColorOS 17**：适配测试中，不作为稳定支持范围
- **前置条件**：仅 KernelSU（含自带 WebUI、WebUI-X / MMRL 等容器）；Magisk / APatch **未验证**

## ⚠️ 风险与副作用（装之前先读）

这个模块做的是"关掉系统干的事"，其中两项需要你明确知道后果。

### 1. 去温控：机身会真的更烫

「性能优化 → 去温控」做两件事，**真正起作用的是第一件**：

- **中和 Oplus 温控档位表**（主路径，2026-12-13 实测）：开机时（`post-fs-data`，早于系统服务启动）把 `/odm/etc/temperature_profile/sys_thermal_control_config.xml` 生成一份中和副本——表中所有 `gear_config` 块（通用档位表 `globalPolicy` + 场景表 `specificScene`，合计 945 条）里 `tempGear ≤ 9` 的 `cpu` / `gpu` 字段改成 `-1`（即不降频），**其余字段与 10 以上高温档位逐字节保留**，然后 bind 覆盖（不写 `/odm`，卸载即还原）。所以 CPU/GPU 不再因中低温度档位被限频，而充电限流、降亮度、限制 modem、禁手电 / 摄像头等保护**从 gear 8 起照旧生效**。
- **兜底**：把白名单内 CPU / GPU / 表面温感 zone 置为 `disabled`（Ace5 实测 31 个，随机型浮动）并清零冷却阀门。本机实测这一路对降频**无效**（内核 cooling device 与 cpufreq 的绑定数为 0，thermal-engine 也无规则句柄），仅在绑定数非 0 的机型上可能起作用。

开启后：

- 机器**不再主动降温**：长时间游戏、录像、导航，尤其边充边玩，机背与电池会比平时明显更热；
- 电池长期工作在高温下会**加速老化**，长期高温存在鼓包风险；
- 温度到芯片临界点时，硬件保护仍会**强制降频甚至关机**——不是"不会热"，而是"最后一刻才管"。

**实测数据（一加 Ace5 / ColorOS16，8×`yes` 满载）**：

| 档位表 | 皮肤峰值 | cpuss-3 峰值 | 出现 L2 / L3 档值的采样点数 |
|---|---|---|---|
| 原厂表 | 54.4°C | 87.6°C | **104**（皮肤 53°C 起锁 `1920/2438/2438/1939MHz`） |
| 中和 `tempGear ≤ 7` | 54.4 ~ 56.6°C | 87.2 ~ 88.4°C | 0（但 56.4°C 那轮进了 gear 8，掉 L2） |
| 中和 `tempGear ≤ 9`（现默认） | 54.5°C（8 分钟长跑） | 86.4°C | **0** |

- **已知残余（与本项无关）**：满载刚起的 20~90 秒内，gold / titanium / prime 常停在 `2572/2572/2169MHz`，随后自行放开到满频。这几个值来自档位表里 `thermal_cpulevel` 的 `boostCeiling`，**原厂表同样出现**。
- **未验证**：`tempGear ≥ 10` 的触发温度、GPU 降频、长时间游戏负载。

所以这一项**默认关闭**，只有在你明确知道自己要什么、并能接受上述后果时才手动打开。日常使用、夏天户外、边充边玩都不建议开。

### 2. 开机崩溃修复：会禁用「WiFi 万能钥匙极速版」

「系统控制与日志 → 开机崩溃修复」对应包 `com.wifi.masterkey.lite`，**默认开启**。它不是一个"优化"，而是一个踩过的坑的补丁：

- 2026-10-02 实测：`system_server` 在 `SyncManager.sendOnUnsyncableAccount()` 里向该 App 的 `AccountSyncV5Service` 发起 `bindService`，抛 `SecurityException: Not allowed to bind to service`，导致 system_server 崩溃循环（单次开机连崩 3 次），机器卡在开机动画进不去系统。
- 禁用该包后，它的 SyncAdapter 不再被枚举，`bindService` 不再发生，开机恢复正常。

**影响**：装有该 App 的设备，「WiFi 万能钥匙极速版」会被禁用（应用不可用）。**没装这个 App 的设备上，本项什么都不做**（脚本先查包是否存在，不存在直接跳过）。

**为什么默认开**：它防的是"进不去系统"，默认开比默认关安全。若你确定不需要，可在界面里关掉——关掉后模块**完全不碰**这个包，既不禁用也不改它的状态。卸载模块时无论开或关，都会按安装前记录的归属基线还原。

## 更新日志

见 [Releases](https://github.com/starlifezzz/Logd_Disabler_ColorOS16/releases) 与提交记录。

## 许可

本项目采用 **CC BY-NC-ND 4.0**（署名-非商业-禁止演绎 4.0 国际协议，全文见 [LICENSE](LICENSE)），CC 家族最严格的一档：

- ❌ **禁止二次修改**：任何魔改、衍生、改造都需事先获得作者授权（获准时也必须署名并声明改动）
- ❌ **禁止商业化**：不得用于任何商业用途
- ✅ 允许非商业目的的原样分享与个人使用：转发须署名原作者并附协议链接
- ❌ 不得移除、隐藏原有版权与协议声明

Copyright © 2026 zhangchongjie

---

## ❤️ 打赏

<p align="center">
  <img src=".github/sponsor/alipay.jpg" width="220" alt="支付宝收款码">
  &nbsp;&nbsp;&nbsp;&nbsp;
  <img src=".github/sponsor/wechat.png" width="220" alt="微信支付收款码">
</p>

用得顺手的话，请作者喝杯奶茶 ☕
