# PowerBar

macOS 菜单栏 + 桌面窗口的实时监控：CPU/GPU 功率与频率（真实读数，来自 `powermetrics`）、整机功率、每个核心的温度、风扇转速、内存使用与一键释放、网络速率，外加一键烤机。

- 菜单栏：按负载变色的小图标 + 分组读数（功率 │ 频率 │ 温度 │ 整机 │ 内存 │ 网络）+ 最近一分钟的功率小曲线，例如 `⚡  CPU 2.60W  GPU 0.79W │ CPU 2.33GHz  GPU 338MHz │ CPU 24°  GPU 23° │ 整机 16.7W │ 内存 24.1G  ◜◝`
- 快捷面板：分"监控"和"显示设置"两页，读数会滚动、状态灯会呼吸、卡片依次浮出来。
- 主窗口：功率与频率 / 温度 / 烤机 / 网络四块卡片，带 2 / 10 / 30 分钟时间曲线，以及全部设置。

## 界面预览

菜单栏（浅色、深色；烤机时图标外圈变成进度环，旁边显示已烤了多久）：

![菜单栏](Screenshots/menu-bar.png)

![菜单栏（深色外观）](Screenshots/menu-bar-dark.png)

主窗口（上半部分、下半部分）：

![主窗口上半部分](Screenshots/main-window-top.png)

![主窗口下半部分](Screenshots/main-window-bottom.png)

点菜单栏图标弹出的快捷面板：

<img src="Screenshots/popover.png" width="380" alt="菜单栏快捷面板：监控">

<img src="Screenshots/popover-settings.png" width="380" alt="菜单栏快捷面板：显示设置">

右键菜单顶上是一条实时读数，菜单开着的时候每秒刷新：

<img src="Screenshots/menu-header.png" width="288" alt="右键菜单顶部的实时读数">

## 安装

要求 Apple 芯片的 Mac，macOS 13 或更新。

1. **下载安装包**（推荐）：到 [Releases](https://github.com/kingdwm/mac-monitor-toolbox/releases) 下载 `PowerBar.dmg`，打开后把 PowerBar 拖进"应用程序"。如果不小心直接在镜像里双击运行了，App 会弹窗提议"安装到应用程序"，点一下即可，它会把自己复制过去并从新位置重新启动。
2. **命令行**：`./install.sh`（编译、装到 `/Applications`、安装守护进程、启动）。
3. 已经装过的话，`sh build.sh` 重新编译后把 `build/PowerBar.app` 拷到 `/Applications` 即可。

**第一次打开**：安装包没有经过苹果签名和公证，macOS 会拦下来，提示无法验证 PowerBar、不许打开。先点「完成」，再打开"系统设置 → 隐私与安全性"，往下翻到"安全性"，会看到"已阻止打开 PowerBar"，点旁边的「仍要打开」并确认，之后就能正常打开了。也可以在终端里执行一次 `xattr -dr com.apple.quarantine /Applications/PowerBar.app`。

第一次打开时如果窗口顶部出现橙色提示"功率守护进程没有在出数据"，点「安装守护进程」，输入一次管理员密码即可。它会以 root 把 App 包里自带的采集脚本装到 `/usr/local/lib/powerbar`，并注册为开机自启的系统服务 `com.damowangking.powerbar.powerd`，两三秒后就有数据。装了、输了密码还是没有数据的话，提示条会自己查出原因并显示出来，见下面[装了守护进程还是没有数据？](#装了守护进程还是没有数据)。

卸载：`./uninstall.sh`。

## 界面

- **主窗口**：启动时自动打开；关掉后 App 仍留在菜单栏，点程序坞图标、菜单"显示 → 主窗口"（⌘1）或快捷面板里的「主窗口」都能再打开。窗口里是功率与频率 / 温度 / 烤机 / 网络四块卡片，带 2 / 10 / 30 分钟时间曲线，以及全部设置。功率卡片里有每个核心的频率（18 根小柱，按核心簇着色，悬停显示活跃占比），上面一行是三个核心簇的汇总；温度卡片里有每个核心的温度。右上角有状态胶囊（烤机时红灯一明一暗）。
- **菜单栏**：左边的小图标颜色跟着芯片功耗走（轻载绿色，越跑越热越往黄、橙、红变）；读数按功率、频率、温度、整机、内存、网络分组，组与组之间有细分隔线；末尾是最近一分钟的功率小曲线（CPU 橙、GPU 绿）。烤机时图标外圈变成进度环，旁边显示已烤了多久。左键弹出快捷面板，右键是菜单。
- **快捷面板**：分"监控"和"显示设置"两页，切换时选中格会滑过去。右上角的状态灯一明一暗（绿色"实时"、红色"烤机 0:42"、橙色"守护进程未运行"）；曲线下面有渐变、末端有一个发亮的点；按钮悬停时底色变亮、按下时缩一下；面板刚打开时各张卡片依次浮出来。**读数本身每秒直接换成新数字，不做动画**：试过数字滚动，看着一卡一卡的，面板开着时 CPU 占用还从 3% 涨到 20% 以上。系统设了"减弱动态效果"时上面这些过渡也都不做。
- **右键菜单**：每项都有图标（主窗口、悬浮窗、开机自启、释放内存、烤机…），顶上是一条实时读数：CPU / GPU / 整机功率、最近一分钟的曲线、温度、内存、网络，菜单开着的时候每秒刷新。
- **桌面悬浮窗**：置顶小窗，可拖动（⌘2 开关）。烤机时顶部多一行计时。
- **程序坞图标**：不想占程序坞位置，在设置里关掉"在程序坞显示图标"，就只剩菜单栏。
- **开机自动启动**：登录后在后台启动，不弹主窗口。
- **退出**：用右键菜单的「退出 PowerBar」，或者主窗口是当前窗口时按 ⌘Q。面板、右键菜单关着的时候 ⌘Q、⌘H 不起作用，原因见下面[说明](#说明)。

## 显示哪些项，自己定

主窗口"设置"卡片和快捷面板的"显示设置"页里都有两张开关表：

- **菜单栏显示**：CPU 功率、GPU 功率、CPU 频率、GPU 频率、CPU 温度、GPU 温度、硬盘温度、整机功率、内存、网络，逐项开关，外加"功率小曲线"（菜单栏里显示了功率读数时才画）。全部关掉时菜单栏只留一个小图标。
- **悬浮窗显示**：同样十项，外加"功率曲线"，与菜单栏互不影响。悬浮窗会按勾选的项自动调整高度。
- 整机功率、硬盘温度这类读数不是每台机器都有（比如笔记本没有整机功率），没有的时候这两项自动不显示。

"CPU 频率"取各核心簇里最高的活跃频率，主窗口里能看到每个簇（P0/P1/S）的频率和活跃占比。频率是 powermetrics 报告的 HW active frequency（采样窗口内活跃时段的平均频率）。

## 温度、风扇与整机功率

这些都直接读机器内部的传感器（SMC 里的键），**不需要 root，也不依赖守护进程**：没装守护进程时功率和频率是 `—`，温度照常显示。

- **每个核心的温度**：这台 M5 Max（Mac17,14）上有 18 个 `Tp0…` 键，正好对应 18 个 CPU 核心，主窗口"温度"卡片里一列小柱，一根是一个核心。
- **CPU 温度**：18 个核心的平均；**CPU 最高**：最热的那个核心。
- **GPU 温度**：70 个 `Tg…` 传感器的平均；**内存**：40 个 `Tm…` 传感器的平均；**硬盘**：`TH0…`。
- **风扇**：`F0Ac`、`F1Ac`，这台机器有两个风扇。
- **整机功率**：`PSTR`，机器内部传感器报的整个机器的功耗。空闲约 7~10 W，CPU + GPU 满载约 180~190 W。只有台式机有这个键。它不是 CPU + GPU 加出来的，而是另一个传感器直接量的，所以比 CPU + GPU 大。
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
  - `powermetrics-sample.txt`：最近一个采样的原始输出。

`powermetrics` 的参数在不同版本的 macOS 上不完全一样。守护进程先按最省事的采样器组合（`cpu_power,gpu_power,thermal`）来，这一组在当前系统上跑不起来（启动后很快退出、一个采样都没出）就自动换下一档：只留 `cpu_power`，再不行就不指定采样器（全部输出）。能用的那一档会记在 `sampler.level` 里，以后一直用它。

## 装了守护进程还是没有数据？

主窗口顶上的橙色提示条会自己查一遍原因，并把结论和要点显示出来；点「拷贝诊断信息」可以把完整报告拷到剪贴板。在终端里跑下面这条，打印的是同一份报告：

```sh
/Applications/PowerBar.app/Contents/MacOS/PowerBar --doctor
```

报告按顺序查这几样，哪一步没通一眼能看出来：

1. 这台 Mac 是不是 Apple 芯片（PowerBar 只支持 Apple 芯片），机型和 macOS 版本；
2. 守护进程的采集脚本、启动项文件在不在；
3. launchd 里有没有这个服务、进程在不在；
4. `powermetrics` 进程在不在跑；
5. 数据文件有没有、是不是新的；
6. 守护进程的运行情况、错误日志的最后几行、`powermetrics` 的原始输出。

常见的几种结论：

- **守护进程还没装上**：点「安装守护进程」。装过了还这样，多半是输密码那一步之后安装脚本失败了，报告里有失败的原因。
- **加载了但进程不在运行**：守护进程启动后立刻退出了，看错误日志。
- **守护进程在跑，powermetrics 没在跑**：`powermetrics` 在这台机器上跑不起来，错误日志里有它自己报的错。换一台 Mac 出现这种情况时，把报告发出来，我按它的系统版本适配。
- **都在跑，但没有写出数据**：`powermetrics` 的输出和这台机器的系统版本对不上。报告最后有它的原始输出，照样发出来。

另外几种"没有数据"是正常的，不是故障：笔记本没有整机功率（`PSTR` 只在台式机上有）；M1–M4 的机器读不到逐核心温度（传感器键名不同，这部分还没在那些机型上验证过）；守护进程没在跑时功率和频率是 `—`，但温度、风扇、烤机都不受影响。

## 开发

```sh
sh build.sh        # 编译到 build/PowerBar.app（图标由 tools/IconGen.swift 生成，首次会慢一点）
sh build.sh dmg    # 另外打一个 build/PowerBar.dmg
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
POWERBAR_POWER_FILE=/tmp/none.json build/PowerBar.app/Contents/MacOS/PowerBar --render /tmp/pb 4   # 把数据文件指到一个不存在的地方，渲染出"没有数据"的提示条和它的诊断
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
- CPU 占用（Mac Studio M5 Max，屏幕亮着、窗口没被遮挡，指单个核心）：只剩菜单栏约 0.1%，开着主窗口约 0.5%，快捷面板开着约 4%。菜单栏每秒更新一次、重画一次合计约 0.25 ms。锁屏或 App 长时间在后台时，系统会让它跑得慢一倍（实测启动约 35 秒后同一段计算的耗时从 0.12 ms 变成 0.23 ms），活动监视器里的数字因此变大——活没有变多，只是跑得慢了。
- 内存"已用"= App 内存 + 联动 + 已压缩（活动监视器口径），文件缓存和空闲另列；`top` 的 used 会把缓存算进去，所以数字更大。
