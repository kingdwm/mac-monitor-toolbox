# PowerBar

macOS 菜单栏 + 桌面窗口的实时监控：CPU/GPU 功率与频率（真实读数，来自 `powermetrics`）、整机功率、每个核心的温度、风扇转速、内存使用与一键释放、网络速率，外加一键烤机。

- 菜单栏：`CPU 1.37W   GPU 0.43W   CPU 2.03GHz   GPU 338MHz   CPU 31°   GPU 31°   硬盘 29°   整机 7.0W   内存 22.0G   ↓15.4K ↑80.9K`
- 主窗口：功率与频率 / 温度 / 烤机 / 网络四块卡片，带 2 / 10 / 30 分钟时间曲线，以及全部设置。

## 界面预览

菜单栏：

![菜单栏](Screenshots/menu-bar.png)

主窗口（上半部分、下半部分）：

![主窗口上半部分](Screenshots/main-window-top.png)

![主窗口下半部分](Screenshots/main-window-bottom.png)

点菜单栏图标弹出的快捷面板：

<img src="Screenshots/popover.png" width="360" alt="菜单栏快捷面板">

## 安装

要求 Apple 芯片的 Mac，macOS 13 或更新。

1. **下载安装包**（推荐）：到 [Releases](https://github.com/kingdwm/mac-monitor-toolbox/releases) 下载 `PowerBar.dmg`，打开后把 PowerBar 拖进"应用程序"。如果不小心直接在镜像里双击运行了，App 会弹窗提议"安装到应用程序"，点一下即可，它会把自己复制过去并从新位置重新启动。
2. **命令行**：`./install.sh`（编译、装到 `/Applications`、安装守护进程、启动）。
3. 已经装过的话，`sh build.sh` 重新编译后把 `build/PowerBar.app` 拷到 `/Applications` 即可。

**第一次打开**：安装包没有经过苹果签名和公证，macOS 会拦下来，提示无法验证 PowerBar、不许打开。先点「完成」，再打开"系统设置 → 隐私与安全性"，往下翻到"安全性"，会看到"已阻止打开 PowerBar"，点旁边的「仍要打开」并确认，之后就能正常打开了。也可以在终端里执行一次 `xattr -dr com.apple.quarantine /Applications/PowerBar.app`。

第一次打开时如果窗口顶部出现橙色提示"功率守护进程未运行"，点「安装守护进程」，输入一次管理员密码即可。它会以 root 把 App 包里自带的采集脚本装到 `/usr/local/lib/powerbar`，并注册为开机自启的系统服务 `com.damowangking.powerbar.powerd`。

卸载：`./uninstall.sh`。

## 界面

- **主窗口**：启动时自动打开；关掉后 App 仍留在菜单栏，点程序坞图标、菜单"显示 → 主窗口"（⌘1）或面板里的「主窗口」都能再打开。窗口里是功率与频率 / 温度 / 烤机 / 网络四块卡片，带 2 / 10 / 30 分钟时间曲线，以及全部设置。功率卡片里有每个核心的频率（18 根小柱，按核心簇着色，悬停显示活跃占比），上面一行是三个核心簇的汇总；温度卡片里有每个核心的温度。
- **菜单栏**：左键弹出快捷面板，右键是菜单（主窗口、悬浮窗、开机自启、释放内存、烤机…）。
- **桌面悬浮窗**：置顶小窗，可拖动（⌘2 开关）。烤机时顶部多一行计时。
- **程序坞图标**：不想占程序坞位置，在设置里关掉"在程序坞显示图标"，就只剩菜单栏。
- **开机自动启动**：登录后在后台启动，不弹主窗口。

## 显示哪些项，自己定

主窗口"设置"卡片和菜单栏面板里都有两张开关表：

- **菜单栏显示**：CPU 功率、GPU 功率、CPU 频率、GPU 频率、CPU 温度、GPU 温度、硬盘温度、整机功率、内存、网络，逐项开关。全部关掉时菜单栏只留一个小图标。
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

主窗口"烤机"卡片、菜单栏面板的「烤机」按钮、右键菜单、菜单"显示 → 开始烤机"（⌘3）都能一键开始：**所有 CPU 核心和 GPU 同时满载**。

- 负载：每个核心一个线程，做"向量乘加 + 内存流式读写"的混合负载；GPU 跑计算着色器。实测 18 个核心全部 100%、频率满血，CPU 60~69 W，GPU 64~76 W，整机约 190 W。
- 时长：1 分钟 / 5 分钟 / 15 分钟 / 30 分钟 / 一直跑，选过的时长会记住；随时可以停。
- 烤机中显示进度、已运行时间，以及 CPU/GPU 的功率和温度、整机功率、风扇转速的当前值与峰值；烤完给出一份峰值小结。
- **保护**：温度连续 5 秒超过 105 °C 自动停止。这台 Mac Studio 满载时核心温度稳定在 88~95 °C、系统热压力仍是 Nominal（没有降频），所以正常烤机不会触发，只防风口被堵这类异常。
- 负载线程的优先级比界面低一级，烤机时主窗口照常每秒刷新；风扇约 90 秒后才开始提速（1000 → 1800 RPM 以上），所以前一分钟温度会一路往上走。

```sh
build/PowerBar.app/Contents/MacOS/PowerBar --stress 30   # 命令行烤机 30 秒，每秒打印功率和各核活跃度
```

## 释放内存

主窗口"内存"卡片、菜单栏面板、右键菜单里都有「释放内存」。点下去做两步：

1. **清理文件缓存**：让 root 守护进程执行系统的 `purge`，把缓存的文件页还给系统（约 1 秒）。守护进程没在跑时跳过。
2. **压缩闲置内存**：短暂申请最多一半物理内存并逐页写入，促使系统把各 App 闲置的内存压缩掉，然后立即全部释放。一旦出现内存压力告警、系统开始换页、空闲见底或达到上限就停手；全程不结束任何进程。

36 GiB 机型实测：已用 22.8 → 17.9 GB，空闲 13.7 → 19.5 GB，约 5 秒，压力等级全程正常、没有换页。被压缩的内存在 App 再次用到时需要解压，会有短暂变慢；可以在设置里关掉"释放内存时压缩闲置内存"。

## 组成

- **PowerBar.app**（普通权限）：菜单栏文字、面板、悬浮窗、主窗口；温度、风扇、整机功率也由它直接读机器内部的传感器，烤机负载也在它的后台线程里跑。
- **功率守护进程**（root，LaunchDaemon）：Apple 芯片的 CPU/GPU 功率只有 root 的 `powermetrics` 能读到，所以由它每秒采样并写入 `/usr/local/var/powerbar/power.json`，App 只读这个文件。

## 开发

```sh
sh build.sh        # 编译到 build/PowerBar.app（图标由 tools/IconGen.swift 生成，首次会慢一点）
sh build.sh dmg    # 另外打一个 build/PowerBar.dmg
build/PowerBar.app/Contents/MacOS/PowerBar --once 2            # 命令行打印一次内存/功率/温度/风扇/整机功率/网络读数
build/PowerBar.app/Contents/MacOS/PowerBar --release all       # 执行一次内存释放并打印前后数据（all / purge / compact）
build/PowerBar.app/Contents/MacOS/PowerBar --stress 30         # 烤机 30 秒，每秒打印功率和各核活跃度
build/PowerBar.app/Contents/MacOS/PowerBar --smc               # 列出这台机器 SMC 里所有温度键、风扇转速、整机功率的当前值
POWERBAR_SELFTEST=1 build/PowerBar.app/Contents/MacOS/PowerBar  # 启动 3 秒后把面板、主窗口、悬浮窗各打开一次并打印状态
build/PowerBar.app/Contents/MacOS/PowerBar --render /tmp/pb 8   # 后台采集 8 秒后把主窗口、面板、悬浮窗各渲染成一张 PNG（/tmp/pb.png 等），并打印菜单栏文字和传感器读数
POWERBAR_RENDER_STRESS=running build/PowerBar.app/Contents/MacOS/PowerBar --render /tmp/pb 12   # 同上，但渲染时烤机正在进行；换成 =report 则渲染烤完后的结果
POWERBAR_CARDS=power,temp build/PowerBar.app/Contents/MacOS/PowerBar            # 调试：主窗口只显示列出的卡片（power/memory/temp/stress/network/settings），逐块排查 CPU 占用
POWERBAR_DEBUG=1 build/PowerBar.app/Contents/MacOS/PowerBar 2>/tmp/pb.log       # 调试：往 stderr 打印窗口可见性的变化，以及每秒采集的间隔和一段固定计算的耗时
swift tools/ls-apps-check.swift                                # 问系统：PowerBar 在不在"已安装应用"列表里、路径对不对
tail -f /usr/local/var/powerbar/powerd.err                     # 守护进程错误日志
```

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
- CPU 占用：只剩菜单栏时约 1.5%，开着主窗口时约 5%（都指单个核心，主窗口每秒重画一次）。锁屏或 App 长时间在后台时，系统会让它跑得慢一倍（实测启动约 35 秒后同一段计算的耗时从 0.12 ms 变成 0.23 ms），活动监视器里的数字因此涨到 15–20%——活没有变多，只是跑得慢了。
- 内存"已用"= App 内存 + 联动 + 已压缩（活动监视器口径），文件缓存和空闲另列；`top` 的 used 会把缓存算进去，所以数字更大。
