#!/data/data/com.termux/files/usr/bin/bash

# ============================================
# Termux 音频倍速脚本（变速不变调）- 批量版
# 依赖: ffmpeg, ffprobe, bc  (pkg install ffmpeg bc)
# ============================================

set -e

# 颜色显示
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

echo -e "${CYAN}========================================${NC}"
echo -e "${CYAN}   音频倍速工具  (批量版)${NC}"
echo -e "${CYAN}========================================${NC}"

# ---- 常见的音频扩展名（用于扫描文件夹）----
AUDIO_EXTS=(
    "mp3" "wav" "aac" "flac" "ogg" "m4a" "wma"
    "opus" "ac3" "ape" "alac" "wv" "dts" "aiff" "au"
)

# ---- 1. 收集输入路径（文件或文件夹，空行结束）----
echo -e "${YELLOW}请输入文件或文件夹路径（每行一个，直接回车结束输入）:${NC}"
input_paths=()
while true; do
    read -p $'路径 > ' input_path
    [ -z "$input_path" ] && break
    input_path="${input_path/#\~/$HOME}"
    input_paths+=("$input_path")
done

if [ ${#input_paths[@]} -eq 0 ]; then
    echo -e "${RED}未输入任何路径，退出${NC}"
    exit 1
fi

# ---- 2. 解析所有路径，去重收集音频文件 ----
echo -e "\n${CYAN}正在扫描文件...${NC}"
declare -A file_set
audio_files=()

find_args=()
for ext in "${AUDIO_EXTS[@]}"; do
    [ ${#find_args[@]} -gt 0 ] && find_args+=(-o)
    find_args+=(-iname "*.$ext")
done

collect_from_path() {
    local path="$1"
    if [ -f "$path" ]; then
        printf '%s\0' "$path"
    elif [ -d "$path" ]; then
        find "$path" -type f \( "${find_args[@]}" \) -print0 2>/dev/null || true
    else
        echo -e "${RED}路径不存在，已跳过: $path${NC}" >&2
    fi
}

for path in "${input_paths[@]}"; do
    if [ -e "$path" ]; then
        while IFS= read -r -d '' f; do
            [ -z "${file_set[$f]-}" ] && file_set[$f]=1 && audio_files+=("$f")
        done < <(collect_from_path "$path")
    else
        echo -e "${RED}路径不存在，已跳过: $path${NC}"
    fi
done

# ---- 3. 检查是否找到文件 ----
total=${#audio_files[@]}
[ $total -eq 0 ] && echo -e "${RED}未找到任何音频文件，退出${NC}" && exit 1

echo -e "${GREEN}共找到 $total 个音频文件${NC}"
echo -e "${YELLOW}────────────────────────────────${NC}"
for ((i=0; i<total; i++)); do echo "  [$((i+1))] ${audio_files[$i]}"; done
echo -e "${YELLOW}────────────────────────────────${NC}"
read -p $'\n是否继续处理以上所有文件？(Y/n): ' confirm
[[ "$confirm" == "n" || "$confirm" == "N" ]] && echo -e "${RED}已取消${NC}" && exit 0

# ---- 4. 输入倍速值 ----
while true; do
    read -p $'\n输入倍速值 (0.5=半速, 1.0=原速, 2.0=两倍, 支持 0.1~10): ' speed
    if [[ "$speed" =~ ^[0-9]+\.?[0-9]*$ ]] && [ "$(echo "$speed > 0" | bc -l 2>/dev/null)" = "1" ]; then
        break
    else
        echo -e "${RED}请输入大于0的数字${NC}"
    fi
done

# ---- 5. 构建 atempo 滤镜链 ----
build_atempo_chain() {
    local target=$1 filters="" remaining=$1
    if (( $(echo "$remaining > 2.0" | bc -l) )); then
        while (( $(echo "$remaining > 2.0" | bc -l) )); do
            filters="${filters}atempo=2.0,"; remaining=$(echo "$remaining / 2.0" | bc -l)
        done
        filters="${filters}atempo=$remaining"
    elif (( $(echo "$remaining < 0.5" | bc -l) )); then
        while (( $(echo "$remaining < 0.5" | bc -l) )); do
            filters="${filters}atempo=0.5,"; remaining=$(echo "$remaining / 0.5" | bc -l)
        done
        filters="${filters}atempo=$remaining"
    else
        filters="atempo=$remaining"
    fi
    echo "$filters"
}

filter_chain=$(build_atempo_chain "$speed")
echo -e "${YELLOW}使用的滤镜链: ${filter_chain}${NC}"

# ---- 6. 批量处理 ----
success_count=0; fail_count=0

# 获取脚本所在目录（作为 fallback 输出目录）
SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"

echo -e "\n${CYAN}════════════════════════════════════${NC}"
echo -e "${CYAN}   开始批量处理  (共 $total 个文件)${NC}"
echo -e "${CYAN}════════════════════════════════════${NC}"

for ((i=0; i<total; i++)); do
    input_file="${audio_files[$i]}"
    idx=$((i+1))

    echo -e "\n${YELLOW}[$idx/$total]${NC} $input_file"

    # 生成输出文件名
    filename=$(basename "$input_file")
    name="${filename%.*}"; ext="${filename##*.}"
    output_dir=$(dirname "$input_file")

    if [ -w "$output_dir" ]; then
        output_file="${output_dir}/${name}_${speed}x.${ext}"
    else
        output_file="${SCRIPT_DIR}/${name}_${speed}x.${ext}"
        echo -e "${YELLOW}   ⚠ 原始目录不可写，已改到脚本目录: ${SCRIPT_DIR}${NC}"
    fi

    # 获取总时长
    total_dur=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$input_file" 2>/dev/null || echo "0")

    # 临时进度文件
    tmp_dir="${TMPDIR:-/data/data/com.termux/files/usr/tmp}"
    tmp_progress=$(mktemp "$tmp_dir/ffmpeg_progress_XXXXXX")

    # ════════════════════════════════════════════
    # ★★★ 修复：&>/dev/null 静音 ffmpeg 所有输出
    # ════════════════════════════════════════════
    ffmpeg -i "$input_file" -filter:a "$filter_chain" -codec:v copy \
        "$output_file" -y -progress "$tmp_progress" &>/dev/null &
    ffmpeg_pid=$!

    # 单行进度监控
    last_pct=""
    while kill -0 "$ffmpeg_pid" 2>/dev/null; do
        if [ -f "$tmp_progress" ]; then
            cur_us=$(grep -o 'out_time_us=[0-9]*' "$tmp_progress" 2>/dev/null | tail -1)
            cur_us="${cur_us#out_time_us=}"

            if [ -n "$cur_us" ] && [ "$total_dur" != "0" ] && [ "$total_dur" != "0.000000" ]; then
                pct=$(echo "scale=1; $cur_us * $speed / ($total_dur * 10000)" | bc -l 2>/dev/null || echo "0")
                pct=$(echo "if ($pct > 100) 100 else $pct" | bc -l 2>/dev/null || echo "$pct")

                if [ "$pct" != "$last_pct" ]; then
                    last_pct="$pct"
                    cur_s=$(echo "scale=2; $cur_us / 1000000" | bc -l 2>/dev/null)
                    h=$(echo "$cur_s / 3600" | bc 2>/dev/null)
                    m=$(echo "($cur_s - $h * 3600) / 60" | bc 2>/dev/null)
                    s=$(echo "scale=1; $cur_s - $h * 3600 - $m * 60" | bc 2>/dev/null)
                    # 单行刷新：\r 回到行首，空格覆盖旧内容
                    printf "\r  ${YELLOW}进度 [%5.1f%%]  %02d:%02d:%05.1f${NC}  " "${pct}" "${h#-}" "${m#-}" "${s#-}"
                fi
            fi
        fi
        sleep 0.2
    done

    # 清理进度行（覆盖为空白行再换行，避免残留）
    printf "\r${NC}%-60s\r" ""

    wait "$ffmpeg_pid"
    ffmpeg_exit_code=$?
    rm -f "$tmp_progress"

    # 检查结果
    if [ $ffmpeg_exit_code -eq 0 ] && [ -f "$output_file" ]; then
        duration_old=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$input_file" 2>/dev/null)
        duration_new=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$output_file" 2>/dev/null)
        echo -e "${GREEN}✅ 完成 #$idx${NC}"
        echo -e "   原时长: ${duration_old%.*} 秒 → 新时长: ${duration_new%.*} 秒"
        echo -e "   输出: $output_file"
        success_count=$((success_count + 1))
    else
        echo -e "${RED}❌ 失败 #$idx: $input_file${NC}"
        [ $ffmpeg_exit_code -ne 0 ] && echo -e "${RED}   ffmpeg 退出码: $ffmpeg_exit_code${NC}"
        fail_count=$((fail_count + 1))
    fi
done

# ---- 7. 汇总 ----
echo -e "\n${CYAN}════════════════════════════════════${NC}"
echo -e "${CYAN}   批量处理完成${NC}"
echo -e "${CYAN}════════════════════════════════════${NC}"
echo -e "${GREEN}✅ 成功: $success_count 个${NC}"
[ $fail_count -gt 0 ] && echo -e "${RED}❌ 失败: $fail_count 个${NC}"
echo -e "倍速: ${speed}x  |  总文件: $total 个"
[ $fail_count -gt 0 ] && exit 1
