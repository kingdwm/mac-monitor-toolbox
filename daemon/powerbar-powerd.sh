#!/bin/sh
# PowerBar 功率采集守护进程，由 launchd 以 root 运行（com.damowangking.powerbar.powerd）。
# 持续运行 powermetrics，把每次采样的功率、核心簇和每个核心的频率写成 JSON，供菜单栏 App 读取。
OUT_DIR=/usr/local/var/powerbar
OUT_FILE=$OUT_DIR/power.json
TMP_FILE=$OUT_DIR/power.json.tmp

# App 发来的"清理文件缓存"请求：看到请求文件就执行 purge，完成后写一个时间戳回去
PURGE_REQUEST=/tmp/powerbar-purge.request
PURGE_DONE=$OUT_DIR/purge.done

mkdir -p "$OUT_DIR" && chmod 755 "$OUT_DIR"
export LC_ALL=C

trap 'exit 0' TERM INT

(
    while true; do
        if [ -f "$PURGE_REQUEST" ] && [ ! -L "$PURGE_REQUEST" ]; then
            # 只接受当前登录用户（/dev/console 的所有者）发来的请求
            if [ "$(stat -f %u "$PURGE_REQUEST")" = "$(stat -f %u /dev/console)" ]; then
                rm -f "$PURGE_REQUEST"
                /usr/sbin/purge && date +%s > "$PURGE_DONE"
            else
                rm -f "$PURGE_REQUEST"
            fi
        fi
        sleep 0.5
    done
) &

# powermetrics 意外退出时等 2 秒重启；正常情况下它一直运行，不会走到这里
while true; do
    /usr/bin/powermetrics --samplers cpu_power,gpu_power,thermal -i 1000 -n -1 2>/dev/null |
    /usr/bin/awk -v tmp="$TMP_FILE" -v out="$OUT_FILE" '
        function flush() {
            if (!have) return
            # 先写临时文件再 mv，避免 App 读到半截内容
            printf "{\"cpu_mw\":%d,\"gpu_mw\":%d,\"ane_mw\":%d,\"combined_mw\":%d,\"thermal\":\"%s\",\"gpu_mhz\":%d,\"gpu_active\":%.2f,\"clusters\":[%s],\"cores\":[%s]}\n", cpu, gpu, ane, comb, thermal, gpu_mhz, gpu_active, clusters, cores > tmp
            close(tmp)
            system("/bin/mv -f " tmp " " out)
        }
        function reset() {
            have = 0
            cpu = gpu = ane = comb = 0
            gpu_mhz = 0
            gpu_active = 0
            clusters = ""
            cores = ""
            current_cluster = ""
            thermal = "unknown"
        }
        # 等一个采样的全部行读完（下一个采样开始）再落盘，这样不依赖各段的先后顺序
        /^\*\*\* Sampled system activity/ { flush(); reset() }
        # 核心簇："P0-Cluster HW active frequency: 1680 MHz"；它后面跟着属于这个簇的各个核心
        /-Cluster HW active frequency:/ {
            name = $1
            sub(/-Cluster$/, "", name)
            current_cluster = name
            cluster_mhz[name] = $5 + 0
        }
        /-Cluster HW active residency:/ {
            name = $1
            sub(/-Cluster$/, "", name)
            value = $5
            sub(/%/, "", value)
            separator = clusters == "" ? "" : ","
            clusters = clusters separator "{\"name\":\"" name "\",\"mhz\":" cluster_mhz[name] ",\"active\":" (value + 0) "}"
        }
        # 每个核心："CPU 0 frequency: 1847 MHz" / "CPU 0 active residency:   3.23% (...)"
        /^CPU [0-9]+ frequency:/ {
            core_mhz[$2] = $4 + 0
            core_cluster[$2] = current_cluster
        }
        /^CPU [0-9]+ active residency:/ {
            value = $5
            sub(/%/, "", value)
            separator = cores == "" ? "" : ","
            cores = cores separator "{\"index\":" $2 ",\"cluster\":\"" core_cluster[$2] "\",\"mhz\":" core_mhz[$2] ",\"active\":" (value + 0) "}"
        }
        /^GPU HW active frequency:/  { gpu_mhz = $5 + 0 }
        /^GPU HW active residency:/  { gpu_active = $5 + 0 }
        /^CPU Power:/                { cpu = $3 + 0 }
        /^GPU Power:/                { gpu = $3 + 0 }
        /^ANE Power:/                { ane = $3 + 0 }
        /^Combined Power/            { comb = $(NF - 1) + 0; have = 1 }
        /Current pressure level:/    { thermal = $NF; gsub(/[^A-Za-z]/, "", thermal) }
        BEGIN { reset() }
    '
    sleep 2
done
