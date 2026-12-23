#!/bin/sh
# 卸载：退出 App、移除开机自启、停止并删除 root 守护进程、删除 App。
set -eu
: "${HOME:?HOME 未设置}"

APP_LABEL=com.damowangking.powerbar.app
DAEMON_LABEL=com.damowangking.powerbar.powerd

pkill -x PowerBar 2>/dev/null || true
launchctl bootout "gui/$(id -u)/$APP_LABEL" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/$APP_LABEL.plist"

sudo launchctl bootout "system/$DAEMON_LABEL" 2>/dev/null || true
sudo rm -f "/Library/LaunchDaemons/$DAEMON_LABEL.plist"
sudo rm -rf /usr/local/lib/powerbar /usr/local/var/powerbar

for dir in /Applications "$HOME/Applications"; do
    if [ -d "$dir/PowerBar.app" ]; then
        if [ -w "$dir" ]; then
            rm -rf "$dir/PowerBar.app"
        else
            sudo rm -rf "$dir/PowerBar.app"
        fi
    fi
done
echo "已卸载 PowerBar 及其守护进程。"
