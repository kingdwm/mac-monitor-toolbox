#!/bin/sh
# 编译 PowerBar.app 到 build/ 目录。带参数 dmg 时另外打一个 build/PowerBar.dmg。
set -eu

cd "$(dirname "$0")"
APP=build/PowerBar.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/daemon"

swiftc -O -target arm64-apple-macos13.0 Sources/*.swift -o "$APP/Contents/MacOS/PowerBar"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# "关于"面板里的致谢（开发者、项目主页）
cp Resources/Credits.html "$APP/Contents/Resources/Credits.html"

# 守护进程的脚本打进 App 包，主窗口里"安装守护进程"按钮要用
cp daemon/powerbar-powerd.sh daemon/install-daemon daemon/com.damowangking.powerbar.powerd.plist "$APP/Contents/Resources/daemon/"

# 图标：生成脚本比现有的 icns 新（或还没有）时重新生成
if [ ! -f Resources/AppIcon.icns ] || [ tools/IconGen.swift -nt Resources/AppIcon.icns ]; then
    rm -rf build/AppIcon.iconset
    swift tools/IconGen.swift build/AppIcon.iconset
    iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

codesign --force --sign - "$APP" >/dev/null 2>&1 || true
echo "已编译：$PWD/$APP"

if [ "${1:-}" = "dmg" ]; then
    rm -rf build/dmg
    mkdir -p build/dmg
    cp -R "$APP" build/dmg/
    ln -s /Applications build/dmg/Applications
    hdiutil create -quiet -volname "PowerBar" -srcfolder build/dmg -ov -format UDZO build/PowerBar.dmg
    echo "已打包：$PWD/build/PowerBar.dmg"
fi
