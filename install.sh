#!/bin/sh
# 安装：编译 → 装到 /Applications（没有写权限就退回 ~/Applications）→ 安装 root 功率守护进程（需要 sudo）→ 启动。
# 不想在这里输 sudo 密码也可以先启动 App，在主窗口里点"安装守护进程"。
set -eu
: "${HOME:?HOME 未设置}"

cd "$(dirname "$0")"
./build.sh

if [ -w /Applications ]; then
    DEST=/Applications
else
    DEST="$HOME/Applications"
    echo "没有 /Applications 的写权限，改装到 $DEST"
fi

pkill -x PowerBar 2>/dev/null || true
# 只动这一次要装进去的那个位置。以前连 ~/Applications 里的一份也一起删，用户放在那儿的东西就这么没了
rm -rf "$DEST/PowerBar.app"
cp -R build/PowerBar.app "$DEST/PowerBar.app"

sudo /bin/sh daemon/install-daemon

open "$DEST/PowerBar.app"
echo "已安装到 $DEST 并启动。"
