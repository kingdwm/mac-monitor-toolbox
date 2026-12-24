#!/bin/sh
# PowerBar 功率采集守护进程，由 launchd 以 root 运行（com.damowangking.powerbar.powerd）。
# 持续运行 powermetrics，把每次采样的功率、核心簇和每个核心的频率写成 JSON，供菜单栏 App 读取。
#
# 输出目录里有几样东西：
#   power.json      最新的一次采样，App 读它
#   daemon.status   守护进程自己的运行情况（用的哪一档采样器、重启过几次、写出了多少个采样），排查"没有数据"先看它
#   powerd.err      错误日志：launchd 把本脚本和 powermetrics 的错误输出都写到这里
#   powermetrics-sample.txt  采样原始输出（首次采样、解析失败或每隔 5 分钟更新一次），排查"输出格式对不上"时看它
#
# 调试时可以用环境变量换掉输出目录和 powermetrics 的路径，不用 root 也能把流程跑一遍。
OUT_DIR=${POWERBARD_OUT_DIR:-/usr/local/var/powerbar}
POWERMETRICS=${POWERBARD_POWERMETRICS:-/usr/bin/powermetrics}
INTERVAL=${POWERBARD_INTERVAL:-1000}
OUT_FILE=$OUT_DIR/power.json
TMP_FILE=$OUT_DIR/power.json.tmp
STATUS_FILE=$OUT_DIR/daemon.status
COUNT_FILE=$OUT_DIR/sample.count
LEVEL_FILE=$OUT_DIR/sampler.level
# 采样原始输出（最多 200 行，按需落盘，避免每秒重复写盘和 fork mv）
RAW_FILE=$OUT_DIR/powermetrics-sample.txt
RAW_TMP=$OUT_DIR/powermetrics-sample.tmp

# App 发来的"清理文件缓存"请求：看到请求文件就执行 purge，完成后写一个时间戳回去
PURGE_REQUEST=/tmp/powerbar-purge.request
PURGE_DONE=$OUT_DIR/purge.done

mkdir -p "$OUT_DIR" && chmod 755 "$OUT_DIR"
export LC_ALL=C

# 收到停止信号就把这一组进程（powermetrics、awk、盯"清理缓存"请求的那个子进程）全部结束掉，自己也不剩。
# 以前只写 trap 'exit 0'：主进程卡在前台的管道上，trap 要等管道结束才执行，powermetrics 不退它就不退，
# launchd 只能等 5 秒再强杀——这 5 秒里重新安装会撞上"服务还在、加载不了"。
trap 'trap - TERM INT; kill 0' TERM INT

log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >&2
}

# 写运行情况：write_status <采样器> <重启次数> <采样数> <上一次的结果>
write_status() {
    {
        echo "updated=$(date '+%Y-%m-%d %H:%M:%S')"
        echo "pid=$$"
        echo "powermetrics=$POWERMETRICS"
        echo "samplers=$1"
        echo "restarts=$2"
        echo "samples=$3"
        echo "last_result=$4"
    } > "$OUT_DIR/daemon.status.tmp" && /bin/mv -f "$OUT_DIR/daemon.status.tmp" "$STATUS_FILE"
}

sample_count() {
    cat "$COUNT_FILE" 2>/dev/null || echo 0
}

# powermetrics 的参数在不同版本的 macOS 上不完全一样。先按最省事的采样器组合来；
# 一档跑不起来（启动后很快退出、一个采样都没出）就换下一档，能用的那一档记下来，以后一直用它。
#   0: cpu_power,gpu_power,thermal   1: 只有 cpu_power   2: 不指定，全部采样器（输出最多，但最全）
level=$(cat "$LEVEL_FILE" 2>/dev/null)
case "$level" in
    0 | 1 | 2) ;;
    *) level=0 ;;
esac
sampler_name() {
    case "$1" in
        0) echo "cpu_power,gpu_power,thermal" ;;
        1) echo "cpu_power" ;;
        *) echo "(全部采样器)" ;;
    esac
}

# 错误日志超过 1 MB 就清空，免得一直出错时越写越大。启动时看一次，以后每次 powermetrics 退出重来时再看一眼
# （一直出错时这个循环每隔几秒到 30 秒转一圈，每圈写两三行；只在启动时看的话，跑上几个星期就没数了）
trim_error_log() {
    if [ -f "$OUT_DIR/powerd.err" ] && [ "$(stat -f %z "$OUT_DIR/powerd.err")" -gt 1048576 ]; then
        : > "$OUT_DIR/powerd.err"
        log "错误日志超过 1 MB，已清空"
    fi
}
trim_error_log

log "守护进程启动（pid $$），采样器档位 ${level}：$(sampler_name "$level")"
write_status "$(sampler_name "$level")" 0 "$(sample_count)" starting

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
        sleep 1
    done
) &

restarts=0
failures=0
# powermetrics 意外退出时等一会儿重启；正常情况下它一直运行，不会走到这里
while true; do
    trim_error_log
    set -- "$POWERMETRICS"
    case "$level" in
        0) set -- "$@" --samplers cpu_power,gpu_power,thermal ;;
        1) set -- "$@" --samplers cpu_power ;;
    esac
    set -- "$@" -i "$INTERVAL"

    before=$(sample_count)
    # 管道放在后台、用 wait 等它：这样停止信号一来 wait 就被打断，上面的 trap 能立刻执行
    "$@" |
        /usr/bin/awk -v tmp="$TMP_FILE" -v out="$OUT_FILE" -v count="$COUNT_FILE" -v start="$before" \
            -v raw_tmp="$RAW_TMP" -v raw="$RAW_FILE" '
            function shquote(s) {
                gsub(/\047/, "\047\\\047\047", s)
                return "\047" s "\047"
            }
            function write_count() {
                print samples > count
                close(count)
            }
            function save_raw() {
                # 把刚读完的这个采样的原文落盘，排查"输出格式对不上"时给 --doctor 看
                if (kept == 0) return
                for (i = 0; i < kept; i++) print buffer[i] > raw_tmp
                close(raw_tmp)
                system("/bin/mv -f " q_raw_tmp " " q_raw)
                kept = 0
            }
            function flush() {
                if (!have) {
                    # 这个采样没解析出功率：留原文
                    save_raw()
                    return
                }
                samples++
                run_samples++
                # 先写临时文件再 mv，避免 App 读到半截内容
                printf "{\"cpu_mw\":%d,\"gpu_mw\":%d,\"ane_mw\":%d,\"combined_mw\":%d,\"thermal\":\"%s\",\"gpu_mhz\":%d,\"gpu_active\":%.2f,\"clusters\":[%s],\"cores\":[%s]}\n", cpu, gpu, ane, comb, thermal, gpu_mhz, gpu_active, clusters, cores > tmp
                close(tmp)
                system("/bin/mv -f " q_tmp " " q_out)
                # 仅前 3 次和每 60 次写 sample.count（退出时在 END 里补写），省掉 98% 的磁盘写与元数据更新
                if (run_samples <= 3 || run_samples % 60 == 0) {
                    write_count()
                }
                # 首轮或每隔 300 个采样留一份原文；平时只存在内存里，不写盘
                if (capturing_raw) {
                    save_raw()
                }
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
                capturing_raw = (run_samples == 0 || run_samples % 300 == 0)
                kept = 0
            }
            # 等一个采样的全部行读完（下一个采样开始）再落盘，这样不依赖各段的先后顺序
            /^\*\*\* Sampled/ {
                flush()
                reset()
            }
            # 每个采样最多留 200 行原文
            {
                if (kept < 200) {
                    buffer[kept++] = $0
                }
            }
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
                clusters = clusters separator "{\"name\":\"" name "\",\"mhz\":" (cluster_mhz[name] + 0) ",\"active\":" (value + 0) "}"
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
                cores = cores separator "{\"index\":" ($2 + 0) ",\"cluster\":\"" core_cluster[$2] "\",\"mhz\":" (core_mhz[$2] + 0) ",\"active\":" (value + 0) "}"
            }
            /^GPU HW active frequency:/  { gpu_mhz = $5 + 0 }
            /^GPU HW active residency:/  { gpu_active = $5 + 0 }
            /^CPU Power:/                { cpu = $3 + 0; have = 1 }
            /^GPU Power:/                { gpu = $3 + 0; have = 1 }
            /^ANE Power:/                { ane = $3 + 0 }
            /^Combined Power/            { comb = $(NF - 1) + 0 }
            /Current pressure level:/    { thermal = $NF; gsub(/[^A-Za-z]/, "", thermal) }
            BEGIN {
                q_tmp = shquote(tmp)
                q_out = shquote(out)
                q_raw_tmp = shquote(raw_tmp)
                q_raw = shquote(raw)
                samples = start + 0
                run_samples = 0
                reset()
            }
            END {
                flush()
                if (run_samples > 0) write_count()
            }
        ' &
    wait $!

    after=$(sample_count)
    restarts=$((restarts + 1))
    log "powermetrics 结束：这次写出 $((after - before)) 个采样（累计 ${after}），采样器档位 ${level}：$(sampler_name "$level")"
    if [ "$after" -gt "$before" ]; then
        # 这一档能用：记下来，以后启动都用它
        [ "$(cat "$LEVEL_FILE" 2>/dev/null)" = "$level" ] || echo "$level" > "$LEVEL_FILE"
        failures=0
        write_status "$(sampler_name "$level")" "$restarts" "$after" ok
        sleep 2
    else
        # 一个采样都没出：换下一档再试。连续失败时等待时间逐次加长，最多 30 秒
        failures=$((failures + 1))
        wait=2
        attempt=1
        while [ "$attempt" -lt "$failures" ] && [ "$wait" -lt 30 ]; do
            wait=$((wait * 2))
            attempt=$((attempt + 1))
        done
        previous=$level
        [ "$level" -lt 2 ] && level=$((level + 1))
        log "powermetrics 没有输出（采样器档位 ${previous}：$(sampler_name "$previous")），${wait} 秒后改用档位 ${level}：$(sampler_name "$level")"
        write_status "$(sampler_name "$level")" "$restarts" "$after" "no output with level $previous; retrying with level $level in ${wait}s"
        sleep "$wait"
    fi
done
