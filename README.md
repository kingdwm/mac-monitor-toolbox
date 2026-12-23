# PowerBar

macOS 菜单栏 + 桌面窗口的实时监控：CPU/GPU 功率与频率（真实读数，来自 `powermetrics`）、整机功率、Mac 笔记本实时充电功率与电池状态、每个核心的温度、风扇转速、内存使用与一键释放、网络速率，外加一键烤机。

**开发者：king大魔王** · [项目主页](https://github.com/kingdwm/mac-monitor-toolbox) · [更新日志与下载](https://github.com/kingdwm/mac-monitor-toolbox/releases)

- 菜单栏：按负载变色的小图标 + 分组读数（功率 │ 频率 │ 温度 │ 整机 │ 充电/电源/电池 │ 内存 │ 网络）+ 最近一分钟的功率小曲线，例如 `⚡  CPU 2.60W  GPU 0.79W │ CPU 2.33GHz  GPU 338MHz │ CPU 24°  GPU 23° │ 整机 16.7W │ 充电 45.2W │ 内存 24.1G  ◜◝`
- 快捷面板：分"监控"和"显示设置"两页，读数会滚动、状态灯会呼吸、卡片依次浮出来。
- 主窗口：功率与频率 / 充电与电池（Mac 笔记本）/ 温度 / 烤机 / 内存 / 网络卡片，带 2 / 10 / 30 分钟时间曲线，以及完整的自定义壁纸与 DIY 工作室。
- 自定义壁纸与 DIY：支持导入本地图片或切换 4 套渐变壁纸预设，自由调节模糊度、暗度遮罩与卡片毛玻璃透明度；支持主题强调色、6 种状态栏图标、自定义前缀/Emoji、状态栏紧凑模式、刷新频率（0.5s / 1s / 2s / 3s）、笔记本离电自动省电、自定义温度告警线及主窗口卡片自由显隐。
- 自动检查更新：有新版本时主窗口、快捷面板、右键菜单里都会提示，点一下自己下载、校验、替换、重启，见[检查更新](#检查更新)。
- 菜单栏空间不够时自动精简（先去掉标签，再逐项收起读数），不会再整个消失，见[菜单栏放不下时](#菜单栏放不下时)。

## 界面预览

菜单栏（浅色、深色；烤机时图标外圈变成进度环，旁边显示已烤了多久）：

![菜单栏](Screenshots/menu-bar.png)

![菜单栏（深色外观）](Screenshots/menu-bar-dark.png)

菜单栏空间不够时自动去掉各格的标签，只留读数（全部打开是 704 点，这样是 447 点；还不够就从网络、内存、整机…往前逐项收起）：

![菜单栏（自动精简）](Screenshots/menu-bar-compact.png)

主窗口（上半部分、下半部分）：

![主窗口上半部分](Screenshots/main-window-top.png)

![主窗口下半部分](Screenshots/main-window-bottom.png)

点菜单栏图标弹出的快捷面板：

<img src="Screenshots/popover.png" width="380" alt="菜单栏快捷面板：监控">

<img src="Screenshots/popover-settings.png" width="380" alt="菜单栏快捷面板：显示设置">

右键菜单顶上是一条实时读数，菜单开着的时候每秒刷新：

<img src="Screenshots/menu-header.png" width="288" alt="右键菜单顶部的实时读数">

有新版本时主窗口顶部的提示条：

<img src="Screenshots/update-banner.png" width="1000" alt="主窗口顶部的更新提示条">

程序菜单「PowerBar → 关于 PowerBar」里的开发者信息：

<img src="Screenshots/about.png" width="284" alt="关于面板：版本、开发者 king大魔王、项目主页">

## 安装

要求 Apple 芯片的 Mac，macOS 13 或更新。

1. **下载安装包**（推荐）：到 [Releases](https://github.com/kingdwm/mac-monitor-toolbox/releases) 下载 `PowerBar.dmg`，打开后把 PowerBar 拖进"应用程序"。如果不小心直接在镜像里双击运行了，App 会弹窗提议"安装到应用程序"，点一下即可，它会把自己复制过去并从新位置重新启动。
2. **命令行**：`./install.sh`（编译、装到 `/Applications`、安装守护进程、启动）。
3. 已经装过的话，`sh build.sh` 重新编译后把 `build/PowerBar.app` 拷到 `/Applications` 即可。

**第一次打开**：安装包没有经过苹果签名和公证，macOS 会拦下来，提示无法验证 PowerBar、不许打开。先点「完成」，再打开"系统设置 → 隐私与安全性"，往下翻到"安全性"，会看到"已阻止打开 PowerBar"，点旁边的「仍要打开」并确认，之后就能正常打开了。也可以在终端里执行一次 `xattr -dr com.apple.quarantine /Applications/PowerBar.app`。

第一次打开时如果窗口顶部出现橙色提示"功率守护进程没有在出数据"，点「安装守护进程」，输入一次管理员密码即可。它会以 root 把 App 包里自带的采集脚本装到 `/usr/local/lib/powerbar`，并注册为开机自启的系统服务 `com.damowangking.powerbar.powerd`，两三秒后就有数据。装了、输了密码还是没有数据的话，提示条会自己查出原因并显示出来，见下面[装了守护进程还是没有数据？](#装了守护进程还是没有数据)。

卸载：`./uninstall.sh`。

## 检查更新

PowerBar 启动 8 秒后会自动问一次 GitHub 上最新的发布版本，之后每 6 小时再问一次；也可以随时点右键菜单或程序菜单里的「检查更新…」。有新版本时：

- **主窗口**顶部出现一条提示：新版本号、更新说明的摘要，右边是「立即更新」「更新内容」「以后再说」；
- **快捷面板**里多出一行「有新版本 vX.Y.Z」，点「更新」即可；
- **右键菜单**里多一项「有新版本 vX.Y.Z…」，点了会先问一句（点了会重新启动 PowerBar）。

点「立即更新」之后：下载发布页上附带的 `PowerBar.dmg` → 核对大小和 SHA-256，和 GitHub 记录的一致才继续 → 挂上镜像，核对里面确实是 PowerBar、版本号也对 → 把新的拷到正在运行的这份旁边 → 旧的挪开、新的顶上（顶不上就把旧的挪回来，一切照旧）→ 重新启动 PowerBar，并清掉旧包。主窗口本来没开着的话，重启以后也不打开。整个过程不弹管理员密码：替换的是你自己装的那份 App；守护进程（root）不会被改动，新版本要是改了采集脚本，主窗口的提示条会让你再点一次「重新安装守护进程」。

检查更新只连 GitHub：每个请求（包括跳转到它的资源服务器）发出之前都核对是 https、主机名在名单里，别的一律不连。请求里只有 PowerBar 的版本号，不带这台机器的任何信息。不想自动检查的话，在设置里关掉"自动检查更新"。

也可以手动更新：到 [Releases](https://github.com/kingdwm/mac-monitor-toolbox/releases) 下载 `PowerBar.dmg`，打开后双击里面的 PowerBar，点「安装到应用程序」——它会把"应用程序"里的旧版本换掉，先请正在运行的旧版本退出，再打开新的。

## 界面

- **主窗口**：启动时自动打开；关掉后 App 仍留在菜单栏，点程序坞图标、菜单"显示 → 主窗口"（⌘1）或快捷面板里的「主窗口」都能再打开。窗口里是功率与频率 / 温度 / 烤机 / 网络四块卡片，带 2 / 10 / 30 分钟时间曲线，以及全部设置。功率卡片里有每个核心的频率（18 根小柱，按核心簇着色，悬停显示活跃占比），上面一行是三个核心簇的汇总；温度卡片里有每个核心的温度。右上角有状态胶囊（烤机时红灯一明一暗）。
- **菜单栏**：左边的小图标颜色跟着芯片功耗走（轻载绿色，越跑越热越往黄、橙、红变）；读数按功率、频率、温度、整机、内存、网络分组，组与组之间有细分隔线；末尾是最近一分钟的功率小曲线（CPU 橙、GPU 绿）。烤机时图标外圈变成进度环，旁边显示已烤了多久。左键弹出快捷面板，右键是菜单。
- **快捷面板**：分"监控"和"显示设置"两页，切换时选中格会滑过去。右上角的状态灯一明一暗（绿色"实时"、红色"烤机 0:42"、橙色"守护进程未运行"）；曲线下面有渐变、末端有一个发亮的点；按钮悬停时底色变亮、按下时缩一下；面板刚打开时各张卡片依次浮出来。**读数本身每秒直接换成新数字，不做动画**：试过数字滚动，看着一卡一卡的，面板开着时 CPU 占用还从 3% 涨到 20% 以上。系统设了"减弱动态效果"时上面这些过渡也都不做。
- **右键菜单**：每项都有图标（主窗口、悬浮窗、开机自启、释放内存、烤机、检查更新、关于…），顶上是一条实时读数：CPU / GPU / 整机功率、最近一分钟的曲线、温度、内存、网络，菜单开着的时候每秒刷新。有新版本时多一项「有新版本 vX.Y.Z…」。
- **桌面悬浮窗**：置顶小窗，可拖动（⌘2 开关）。烤机时顶部多一行计时。
- **程序坞图标**：不想占程序坞位置，在设置里关掉"在程序坞显示图标"，就只剩菜单栏。
- **开机自动启动**：登录后在后台启动，不弹主窗口。
- **退出**：用右键菜单的「退出 PowerBar」，或者主窗口是当前窗口时按 ⌘Q。面板、右键菜单关着的时候 ⌘Q、⌘H 不起作用，原因见下面[说明](#说明)。

## 菜单栏放不下时

菜单栏项放不下时（带刘海的 MacBook 上，菜单栏右侧能放第三方图标的地方只有三四百点，而完整的一串读数有五六百点），macOS 不裁剪、也不报错，而是把这一项整个挪到屏幕外面——看上去就是 PowerBar 从菜单栏里消失了。v0.5.5 起它会自己发现这件事并按档精简，直到放得下：

1. 去掉功率小曲线；
2. 去掉各格的标签，只留读数（W 是功率、GHz 是频率、° 是温度，整机和内存各有颜色，照样认得出）；
3. 从优先级最低的一项开始逐个收起：网络 → 内存 → 整机功率 → 硬盘温度 → GPU 温度 → CPU 温度 → GPU 频率 → CPU 频率 → GPU 功率，功率留到最后；
4. 实在连一格读数都放不下，就只剩一个按负载变色的小图标，读数点开面板看。

精简了的时候，快捷面板和主窗口的"显示设置"里会有一句"菜单栏放不下，已自动…"。想多显示几项，可以在"菜单栏显示"里少勾几项，或者去掉别的程序的菜单栏图标。切到菜单更短的程序时，它会放开回那个程序下放得下的最宽一档；换了分辨率、插拔显示器、改了"菜单栏显示"里的开关，也会从头再试一遍完整的。

"自动隐藏菜单栏"开着的时候菜单栏本来就藏着，鼠标移到屏幕顶边才出来，这不算放不下。

## 显示哪些项，自己定

主窗口"设置"卡片和快捷面板的"显示设置"页里都有两张开关表：

- **菜单栏显示**：CPU 功率、GPU 功率、CPU 频率、GPU 频率、CPU 温度、GPU 温度、硬盘温度、整机功率、充电功率（仅 Mac 笔记本显示）、内存、网络，逐项开关，外加"功率小曲线"（菜单栏里显示了功率读数时才画）。全部关掉时菜单栏只留一个小图标。
- **悬浮窗显示**：同样支持上述全部指标，外加"功率曲线"，与菜单栏互不影响。悬浮窗会按勾选的项自动调整高度。
- 整机功率、充电功率、硬盘温度这类读数不是每台机器都有（比如台式机没有电池与充电功率），没有的时候自动不显示。

"CPU 频率"取各核心簇里最高的活跃频率，主窗口里能看到每个簇（P0/P1/S）的频率和活跃占比。频率是 powermetrics 报告的 HW active frequency（采样窗口内活跃时段的平均频率）。

## 温度、风扇与整机功率

这些都直接读机器内部的传感器（SMC 里的键），**不需要 root，也不依赖守护进程**：没装守护进程时功率和频率是 `—`，温度照常显示。

- **每个核心的温度**：这台 M5 Max（Mac17,14）上有 18 个 `Tp0…` 键，正好对应 18 个 CPU 核心，主窗口"温度"卡片里一列小柱，一根是一个核心。
- **CPU 温度**：18 个核心的平均；**CPU 最高**：最热的那个核心。
- **GPU 温度**：70 个 `Tg…` 传感器的平均；**内存**：40 个 `Tm…` 传感器的平均；**硬盘**：`TH0…`。
- **风扇**：`F0Ac`、`F1Ac`，这台机器有两个风扇。
- **整机功率**：`PSTR`，机器内部传感器报的整个机器的功耗。空闲约 7~10 W，CPU + GPU 满载约 180~190 W。它不是 CPU + GPU 加出来的，而是另一个传感器直接量的，所以比 CPU + GPU 大（台式机与较新的 Apple 芯片笔记本均支持）。
- **充电功率与电池**（仅 Mac 笔记本显示，不需要 root 也不依赖守护进程）：优先通过 SMC 直流输入传感器（`PDTR` / `VD0R` / `ID0R`）每秒实时读取充电器输入功率与电压/电流（比 IORegistry `PowerTelemetryData` 的 15~60 秒刷新快得多），不支持的机型自动回退至 `AppleSmartBattery` 遥测；同时展示电池净充放电功率（正数为充入电池、负数为放电）、适配器协商规格（如 `70 W · 20V / 3.5A`）、电量百分比、剩余时间、循环次数、健康度、电池温度以及历史功率曲线。
- **其他功率**：整机功率减去 CPU、GPU、ANE，也就是内存、硬盘、风扇和芯片其余部分的功耗。主窗口和面板里 **CPU + GPU + ANE + 其他 = 整机功率**，待机时其他约 10 W，满载约 60 W。它是两个来源相减得来的：整机功率是即时值，芯片功率是上一秒的平均值，所以按同一秒对齐；负载刚变化、或者 powermetrics 偶尔报出一秒的偏差值时，两边对不上，这一秒就沿用上一秒的读数（最多两秒）。
- 70 °C 起偏热变橙，90 °C 起过热变红，菜单栏、悬浮窗、主窗口、面板一致。

各组的归属是按负载实验定的：CPU 满载时 18 个 `Tp` 键涨 30~40 °C，GPU 满载时 `Tg` 键涨 10~14 °C。**核心编号是传感器自己的顺序**，苹果没有公开传感器和核心的对应关系，所以它和"每个核心的频率"那一栏的编号不对应；而且裸片导热很快，各核心的读数非常接近（待机时相差约 2 °C）。

每秒读约 85 个键（GPU 和内存的传感器数值很接近，是抽样读的），放在后台线程，约占单核 0.2% 的 CPU。SMC 里读不到逐核心温度的机器（M1–M4 的键名不同）会把 `Tp`/`Te` 键归成一组 CPU 传感器，这部分只按公开的键名写了、没有在那些机型上验证过；SMC 整个用不了时退回 HID 传感器（`PMU tdie` 等，分不出单个核心）。

## 烤机

主窗口"烤机"卡片、快捷面板的「烤机」按钮、右键菜单、菜单"显示 → 开始烤机"（⌘3）都能一键开始：**所有 CPU 核心和 GPU 同时满载**。

- 负载：每个核心一个线程，做"向量乘加 + 内存流式读写"的混合负载；GPU 跑计算着色器。实测 18 个核心全部 100%、频率满血，CPU 60~69 W，GPU 64~76 W，整机约 190 W。
- 时长：1 分钟 / 5 分钟 / 15 分钟 / 30 分钟 / 一直跑，选过的时长会记住；随时可以停。
- 烤机中显示进度、已运行时间，以及 CPU/GPU 的功率和温度、整机功率、风扇转速的当前值与峰值；烤完给出一份峰值小结。
- **保护**：温度连续 5 秒超过 105 °C 自动停止。这台 Mac Studio 满载时核心温度稳定在 88~95 °C、系统热压力仍是 Nominal（没有降频），所以正常烤机不会触发，只防风口被堵这类异常。
- 负载线程的优先级比界面低一级，烤机时主窗口照常每秒刷新；风扇约 90 秒后才开始提速（1000 → 1800 RPM 以上），所以前一分钟温度会一路往上走。

```sh
build/PowerBar.app/Contents/MacOS/PowerBar --stress 30   # 命令行烤机 30 秒，每秒打印功率和各核活跃度
```

## 释放内存

主窗口"内存"卡片、快捷面板、右键菜单里都有「释放内存」。点下去做两步：

1. **清理文件缓存**：让 root 守护进程执行系统的 `purge`，把缓存的文件页还给系统（约 1 秒）。守护进程没在跑时跳过。
2. **压缩闲置内存**：短暂申请最多一半物理内存并逐页写入，促使系统把各 App 闲置的内存压缩掉，然后立即全部释放。一旦出现内存压力告警、系统开始换页、空闲见底或达到上限就停手；全程不结束任何进程。

36 GiB 机型实测：已用 22.8 → 17.9 GB，空闲 13.7 → 19.5 GB，约 5 秒，压力等级全程正常、没有换页。被压缩的内存在 App 再次用到时需要解压，会有短暂变慢；可以在设置里关掉"释放内存时压缩闲置内存"。

## 组成

- **PowerBar.app**（普通权限）：菜单栏、快捷面板、悬浮窗、主窗口；温度、风扇、整机功率也由它直接读机器内部的传感器，烤机负载也在它的后台线程里跑。
- **功率守护进程**（root，LaunchDaemon）：Apple 芯片的 CPU/GPU 功率只有 root 的 `powermetrics` 能读到，所以由它每秒采样并写入 `/usr/local/var/powerbar/`，App 只读这里的文件：
  - `power.json`：最新的一次采样；
  - `daemon.status`：守护进程自己的运行情况（用的哪一档采样器、重启过几次、写出了多少个采样）；
  - `powerd.err`：错误日志，powermetrics 的报错也在这里（没有被丢掉）；
  - `powermetrics-sample.txt`：最近一个采样的原始输出；
  - `install.log`：最近几次安装的经过（卸旧服务、加载、有没有出数据）。

`powermetrics` 的参数在不同版本的 macOS 上不完全一样。守护进程先按最省事的采样器组合（`cpu_power,gpu_power,thermal`）来，这一组在当前系统上跑不起来（启动后很快退出、一个采样都没出）就自动换下一档：只留 `cpu_power`，再不行就不指定采样器（全部输出）。能用的那一档会记在 `sampler.level` 里，以后一直用它。

守护进程收到停止信号会立刻退出（0.5.3 起）。安装脚本会先卸掉旧服务，**等到它真的从 launchd 里消失**再去加载新的，加载失败会重试、加载后再核对一次服务还在，不行还会退到老接口试一次。0.5.2 及之前的脚本没有等够：旧守护进程收到停止信号后要在 launchd 里挂 5 秒左右才消失，脚本 5 秒不到就去加载，撞上"服务还在"报错中止，随后旧服务也退了，结果一个都不剩。

安装脚本还会**去掉拷出来的文件上的下载隔离标记**（0.5.3 起）：PowerBar 是从网上下载的话，包里的文件都带着这个标记，`install` 拷贝时会把它一起带到 `/Library/LaunchDaemons`；而 launchd 不肯加载带隔离标记的启动项文件，报的错（`Bootstrap failed: 5`）和上面"旧服务还在"一模一样。

## 装了守护进程还是没有数据？

主窗口顶上的橙色提示条会自己查一遍原因，并把结论和要点显示出来；点「拷贝诊断信息」可以把完整报告拷到剪贴板。在终端里跑下面这条，打印的是同一份报告：

```sh
/Applications/PowerBar.app/Contents/MacOS/PowerBar --doctor
```

报告按顺序查这几样，哪一步没通一眼能看出来：

1. 这台 Mac 是不是 Apple 芯片（PowerBar 只支持 Apple 芯片），机型和 macOS 版本；
2. 守护进程的采集脚本、启动项文件在不在（采集脚本是不是 App 自带的这一份，还是旧版本）；
3. launchd 里有没有这个服务、启动项文件上有没有下载隔离标记、进程在不在；
4. `powermetrics` 进程在不在跑；
5. 数据文件有没有、是不是新的；
6. 守护进程的运行情况、错误日志的最后几行、`powermetrics` 的原始输出、最近一次安装的日志；
7. 菜单栏项：主屏幕的宽度和有没有刘海、正在运行的 PowerBar 收到了哪一档、有没有被设成隐藏。

常见的几种结论：

- **守护进程还没装上**：点「安装守护进程」。装过了还这样，多半是输密码那一步之后安装脚本失败了，提示条和报告里有失败的原因。
- **文件装上了，launchd 里没有这个服务**：报告里"launchd"那一行会写明是哪一种（两种的报错一模一样，只能看文件上有没有标记）。
  - **启动项文件带着下载隔离标记**：PowerBar 是从网上下载的，包里的文件拷出来时带上了它，系统因此拒绝加载。这是"装了 0.5.2、输了密码却一直没数据"的那台 M5 上的原因。0.5.3 起的安装脚本会先去掉它：点「重新安装守护进程」就行；用的还是旧版本，先把 PowerBar 更新了（0.5.4 起可以在 App 里直接更新）。
  - **没有隔离标记**：上一次安装在卸掉旧服务以后没能把新的加载上（0.5.2 及之前的安装脚本会这样）。点「重新安装守护进程」再试一次就行——这时已经没有旧服务可卸，不会再撞上。
- **加载了但进程不在运行**：守护进程启动后立刻退出了，看错误日志。
- **守护进程在跑，powermetrics 没在跑**：`powermetrics` 在这台机器上跑不起来，错误日志里有它自己报的错。换一台 Mac 出现这种情况时，把报告发出来，我按它的系统版本适配。
- **都在跑，但没有写出数据**：`powermetrics` 的输出和这台机器的系统版本对不上。报告最后有它的原始输出，照样发出来。

另外几种"没有数据"是正常的，不是故障：笔记本没有整机功率（`PSTR` 只在台式机上有）；M1–M4 的机器读不到逐核心温度（传感器键名不同，这部分还没在那些机型上验证过）；守护进程没在跑时功率和频率是 `—`，但温度、风扇、烤机都不受影响。

## 菜单栏里找不到 PowerBar？

- **菜单栏放不下**：见上面[菜单栏放不下时](#菜单栏放不下时)。v0.5.4 及之前的版本在这种情况下一项都不显示；更新到 v0.5.5 就会自动精简。
- **被设成了隐藏**：在 系统设置 → 控制中心 的「菜单栏」里把 PowerBar 关掉了，或者不小心按住 ⌘ 把它拖出了菜单栏。回到同一个地方改成在菜单栏显示。
- **上次没有正常退出**（崩溃、被强杀、断电）：v0.5.4 及之前的版本启动时会被系统的"要不要恢复窗口"对话框卡住，一直不出现；v0.5.5 起这个对话框会被自动选成"不重新打开"。
- **菜单栏本身是自动隐藏的**：鼠标移到屏幕顶边看。

分不清是哪一种，把 `PowerBar --doctor` 的输出发出来：报告里"菜单栏项"那一节有主屏幕的宽度和有没有刘海、正在运行的 PowerBar 收到了哪一档、有没有被设成隐藏。

## 开发

```sh
sh build.sh        # 编译到 build/PowerBar.app（图标由 tools/IconGen.swift 生成，首次会慢一点）
sh build.sh dmg    # 另外打一个 build/PowerBar.dmg
build/PowerBar.app/Contents/MacOS/PowerBar --version            # 版本、构建号和开发者
build/PowerBar.app/Contents/MacOS/PowerBar --once 2            # 命令行打印一次内存/功率/温度/风扇/整机功率/网络读数
build/PowerBar.app/Contents/MacOS/PowerBar --release all       # 执行一次内存释放并打印前后数据（all / purge / compact）
build/PowerBar.app/Contents/MacOS/PowerBar --stress 30         # 烤机 30 秒，每秒打印功率和各核活跃度
build/PowerBar.app/Contents/MacOS/PowerBar --smc               # 列出这台机器 SMC 里所有温度键、风扇转速、整机功率的当前值
build/PowerBar.app/Contents/MacOS/PowerBar --doctor            # 守护进程诊断：机器、文件、launchd、进程、数据、日志一项项查一遍
POWERBAR_SELFTEST=1 build/PowerBar.app/Contents/MacOS/PowerBar  # 启动 3 秒后把面板、右键菜单、主窗口、悬浮窗各打开一次并打印状态（面板和菜单关掉后 PowerBar 是否还留在前台、没有主窗口时 ⌘Q 是否被挡住）
POWERBAR_SELFTEST=popover build/PowerBar.app/Contents/MacOS/PowerBar --background  # 调试：把面板打开一直开着（量面板开着时的 CPU 占用）
build/PowerBar.app/Contents/MacOS/PowerBar --render /tmp/pb 8   # 后台采集 8 秒后把菜单栏（浅色/深色/按下）、右键菜单顶部的实时读数、主窗口、面板的两页、悬浮窗各渲染成 PNG（/tmp/pb.png、/tmp/pb-popover.png 等），并打印菜单栏读数和传感器读数
POWERBAR_RENDER_SCALE=2 build/PowerBar.app/Contents/MacOS/PowerBar --render /tmp/pb 8   # 同上，出两倍图（README 里的界面图就是这么来的）
POWERBAR_RENDER_STRESS=running build/PowerBar.app/Contents/MacOS/PowerBar --render /tmp/pb 12   # 同上，但渲染时烤机正在进行；换成 =report 则渲染烤完后的结果
POWERBAR_BENCH=1 build/PowerBar.app/Contents/MacOS/PowerBar --render /tmp/pb 5   # 顺带量一下菜单栏更新一次、重画一次各要多少毫秒
POWERBAR_POWER_FILE=/tmp/none.json build/PowerBar.app/Contents/MacOS/PowerBar --render /tmp/pb 4   # 把数据文件指到一个不存在的地方，渲染出"没有数据"的提示条和它的诊断（再加 POWERBAR_RENDER_INSTALL_FAIL=1 连"安装失败"的样子一起摆出来）
POWERBAR_RENDER_UPDATE=1 build/PowerBar.app/Contents/MacOS/PowerBar --render /tmp/pb 6   # 同上，但摆出"有新版本"的提示条和面板里那一行
build/PowerBar.app/Contents/MacOS/PowerBar --render-about /tmp/about.png   # 把"关于"面板渲染成图片
build/PowerBar.app/Contents/MacOS/PowerBar --check-update       # 问 GitHub 上最新的版本并打印结果（POWERBAR_UPDATE_CURRENT=0.5.2 可以假装自己是旧版本）
POWERBAR_SELFTEST=update POWERBAR_UPDATE_CURRENT=0.5.2 /Applications/PowerBar.app/Contents/MacOS/PowerBar   # 调试：把"查到新版本 → 下载 → 校验 → 替换 → 重启"整个走一遍，会真的把这份 App 换成 GitHub 上的版本
build/PowerBar.app/Contents/MacOS/PowerBar --install-update v0.5.3   # 命令行版：下载指定版本的发布包，校验后把这份 App 换成它并重新打开
POWERBAR_SELFTEST=status build/PowerBar.app/Contents/MacOS/PowerBar --background   # 调试：每秒报一次菜单栏项的状态（第几档、多宽、窗口在不在屏幕上、前台程序记得放得下哪一档），5 次后退出
POWERBAR_SELFTEST=status POWERBAR_STATUS_EXTRA_LENGTH=400 build/PowerBar.app/Contents/MacOS/PowerBar --background   # 同上，给每一档人为加上 400 点，在屏幕宽的机器上看"放不下 → 自动精简"（600 点收得更多）
POWERBAR_RENDER_STATUS_LEVELS=1,2,3,6 POWERBAR_RENDER_SCALE=2 build/PowerBar.app/Contents/MacOS/PowerBar --render /tmp/pb 5   # 把精简到这几档的菜单栏各渲染一张（/tmp/pb-status-level2.png…）
POWERBAR_RENDER_FIT_NOTE=1 build/PowerBar.app/Contents/MacOS/PowerBar --render /tmp/pb 5   # 摆出"菜单栏放不下，已自动精简"的提示条
POWERBAR_SELFTEST=crash build/PowerBar.app/Contents/MacOS/PowerBar   # 调试：启动 2 秒后故意崩溃，用来看下一次启动时系统的"要不要恢复窗口"对话框会不会被自动关掉
POWERBAR_DEBUG=1 build/PowerBar.app/Contents/MacOS/PowerBar --background   # 往 stderr 打印启动走到哪一步（applicationWillFinishLaunching / 有没有被对话框挡住 / applicationDidFinishLaunching）
POWERBAR_CARDS=power,temp build/PowerBar.app/Contents/MacOS/PowerBar            # 调试：主窗口只显示列出的卡片（power/memory/temp/stress/network/settings），逐块排查 CPU 占用
POWERBAR_DEBUG=1 build/PowerBar.app/Contents/MacOS/PowerBar 2>/tmp/pb.log       # 调试：往 stderr 打印窗口可见性的变化，以及每秒采集的间隔和一段固定计算的耗时
swift tools/ls-apps-check.swift                                # 问系统：PowerBar 在不在"已安装应用"列表里、路径对不对
tail -f /usr/local/var/powerbar/powerd.err                     # 守护进程日志（启动、换采样器、powermetrics 的报错都在这里）
```

守护进程脚本不用 root 也能测：`POWERBARD_OUT_DIR=/tmp/powerbar-test POWERBARD_POWERMETRICS=/path/to/假的-powermetrics /bin/sh daemon/powerbar-powerd.sh`——把 `powermetrics` 换成一个会报错退出、或者输出假采样的脚本，就能看它怎么换采样器、怎么记状态。写这两个 shell 脚本时注意：系统自带的 bash 在某些语言环境下，会把紧跟在 `$变量` 后面的中文字节也当成变量名的一部分，变量后面是中文时要写 `${变量}`。

注意：直接从 `build/` 目录或挂载的 DMG 里运行 App（包括上面的自检和 `--render`），系统会把那个路径也登记成一个应用，"应用"界面里就可能找不到正式安装的那份。测试完记得清理：

```sh
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$LSREG" -u "$PWD/build/PowerBar.app" && "$LSREG" -f /Applications/PowerBar.app && killall Dock
```

## 说明

- `powermetrics` 给出的是 SoC（CPU+GPU+ANE）估算功率；"整机功率"是机器内部传感器（SMC 的 `PSTR`）报的数，包含芯片以外的部分，但不是在插座上量的市电功率，和计量插座的读数会有出入。想知道插座上的准确数字还是要用计量插座。
- 守护进程没运行时，功率和频率显示为 `--` / `—`；温度、风扇、整机功率、烤机都不受影响。
- 温度来自芯片里的传感器，不同 App 取的传感器不同，数字对不上是正常的。
- 读 SMC 用的是 AppleSMC 的用户客户端，和内核交换的结构体必须正好 80 字节；程序启动时会核对，对不上就不用 SMC。兜底的 HID 传感器用的是 IOKit 里的私有接口，按名字在运行时查找，找不到就不显示。系统升级后这些接口万一没了，温度显示为 `—`，其他功能照常。
- **为什么关掉面板以后，过一会状态栏就没了（v0.5.2 修掉）**：PowerBar 是带程序坞图标的普通 App。旧版本里，点过面板或右键菜单以后它还留在前台，你接着按 ⌘Q 想退出别的程序，退掉的却是 PowerBar；而且程序菜单里"退出"的可用状态校验一直没生效。现在面板、右键菜单、主窗口一关，就把前台还给之前的程序，只有主窗口是当前窗口时 ⌘Q、⌘H 才起作用。要退出 PowerBar，用右键菜单的「退出 PowerBar」，或者先把主窗口调到最前面再按 ⌘Q。
- **动画的取舍**：读数每秒直接换成新数字，不做过渡。给每秒都在变的数字加滚动动画（SwiftUI 的 `contentTransition(.numericText())`）试过：看着一卡一卡的，面板开着时 CPU 占用还从 4% 涨到 22%。呼吸灯用 Core Animation 的循环动画来做，不触发界面重绘；用 `TimelineView` 驱动的动画每帧都要把整个面板重画一遍，别用。
- **为什么自己更新时不用输密码，也不用装 Sparkle**：替换的只是当前用户装的那份 App 包（`/Applications` 对管理员用户可写；挪不动就退回"到发布页面手动下载"），守护进程不动。发布包的来路靠两样东西保证：请求只发给 GitHub（每一跳都核对主机名），下载下来的包要和 GitHub 记录的 SHA-256 一致。在 macOS 27.3 上实测，用 `URLSession` 下载的文件不带下载隔离标记，所以更新完重新启动不会再被 Gatekeeper 拦一次；如果哪天系统给它加上了标记，就照常走"仍要打开"，PowerBar 不会自己去掉它。
- **菜单栏项放不下时系统是怎么处理的**（macOS 27.3 上实测）：不裁剪、不报错，把这一项的窗口整个挪到屏幕下方外面（纵坐标变成 −30，高度不变），这时 `statusItem.isVisible` 和 `window.isVisible` 都还是 1，只有看窗口的位置才知道。所以在"系统把菜单栏项挪动了"（`NSWindow.didMoveNotification`）、换了屏幕参数、切换前台程序时各检查一次，平时每秒顺手看一次。被用户设成隐藏是另一种样子：窗口在原点、高度是 0，不算放不下。那个设置在 macOS 27 上存的是 `NSStatusItem VisibleCC <autosaveName>`。
- **别在 UserDefaults 变化的通知回调里写 UserDefaults**：写会同步再发一次通知，回调里要是直接重画、重画又去写，就成了无限递归，一秒钟内栈溢出崩溃（v0.5.5 开发时真的崩了才发现）。回调里只安排下一轮 run loop 再重画，写之前先比较、只在变了的时候写。
- **启动时可能被系统的"恢复窗口"对话框卡住**：上一次是崩溃或被强杀的话，处理启动事件时 AppKit 会先弹"要不要恢复窗口"，`applicationDidFinishLaunching` 排在它后面，菜单栏项就出不来。挂在菜单栏的后台程序不能等用户点，所以 `applicationWillFinishLaunching` 里挂一个 `.modalPanel` 模式的定时器盯着，一出现模态窗口就替用户按"不重新打开"（主窗口和悬浮窗也设了 `isRestorable = false`，位置本来是自己记的）。
- CPU 占用（Mac Studio M5 Max，屏幕亮着、窗口没被遮挡，指单个核心）：只剩菜单栏约 0.1%，开着主窗口约 0.5%，快捷面板开着约 4%。菜单栏每秒更新一次、重画一次合计约 0.25 ms。锁屏或 App 长时间在后台时，系统会让它跑得慢一倍（实测启动约 35 秒后同一段计算的耗时从 0.12 ms 变成 0.23 ms），活动监视器里的数字因此变大——活没有变多，只是跑得慢了。
- 内存"已用"= App 内存 + 联动 + 已压缩（活动监视器口径），文件缓存和空闲另列；`top` 的 used 会把缓存算进去，所以数字更大。
