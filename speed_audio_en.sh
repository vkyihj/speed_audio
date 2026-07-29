#!/data/data/com.termux/files/usr/bin/bash

# ============================================
# Termux Audio Speed Changer (Batch) - EN
# Dependencies: ffmpeg, ffprobe, bc (pkg install ffmpeg bc)
# ============================================

set -e

# Color codes
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

echo -e "${CYAN}========================================${NC}"
echo -e "${CYAN}   Audio Speed Changer  (Batch)${NC}"
echo -e "${CYAN}========================================${NC}"

# ---- Common audio file extensions (for folder scanning) ----
AUDIO_EXTS=(
    "mp3" "wav" "aac" "flac" "ogg" "m4a" "wma"
    "opus" "ac3" "ape" "alac" "wv" "dts" "aiff" "au"
)

# ---- 1. Collect input paths (files or folders, empty line to finish) ----
echo -e "${YELLOW}Enter file/folder paths (one per line, press Enter on empty line to finish):${NC}"
input_paths=()
while true; do
    read -p $'Path > ' input_path
    [ -z "$input_path" ] && break
    input_path="${input_path/#\~/$HOME}"
    input_paths+=("$input_path")
done

if [ ${#input_paths[@]} -eq 0 ]; then
    echo -e "${RED}No paths entered, exiting${NC}"
    exit 1
fi

# ---- 2. Resolve all paths, deduplicate and collect audio files ----
echo -e "\n${CYAN}Scanning files...${NC}"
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
        echo -e "${RED}Path does not exist, skipped: $path${NC}" >&2
    fi
}

for path in "${input_paths[@]}"; do
    if [ -e "$path" ]; then
        while IFS= read -r -d '' f; do
            [ -z "${file_set[$f]-}" ] && file_set[$f]=1 && audio_files+=("$f")
        done < <(collect_from_path "$path")
    else
        echo -e "${RED}Path does not exist, skipped: $path${NC}"
    fi
done

# ---- 3. Check if any files were found ----
total=${#audio_files[@]}
[ $total -eq 0 ] && echo -e "${RED}No audio files found, exiting${NC}" && exit 1

echo -e "${GREEN}Found $total audio file(s)${NC}"
echo -e "${YELLOW}────────────────────────────────${NC}"
for ((i=0; i<total; i++)); do echo "  [$((i+1))] ${audio_files[$i]}"; done
echo -e "${YELLOW}────────────────────────────────${NC}"
read -p $'\nProceed with all the above files? (Y/n): ' confirm
[[ "$confirm" == "n" || "$confirm" == "N" ]] && echo -e "${RED}Cancelled${NC}" && exit 0

# ---- 4. Input speed factor ----
while true; do
    read -p $'\nEnter speed factor (0.5=half speed, 1.0=normal, 2.0=double, supports 0.1~10): ' speed
    if [[ "$speed" =~ ^[0-9]+\.?[0-9]*$ ]] && [ "$(echo "$speed > 0" | bc -l 2>/dev/null)" = "1" ]; then
        break
    else
        echo -e "${RED}Please enter a number greater than 0${NC}"
    fi
done

# ---- 5. Build atempo filter chain ----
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
echo -e "${YELLOW}Filter chain: ${filter_chain}${NC}"

# ---- 6. Batch processing ----
success_count=0; fail_count=0

# Get script directory (as fallback output directory)
SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"

echo -e "\n${CYAN}════════════════════════════════════${NC}"
echo -e "${CYAN}   Starting batch processing  ($total file(s))${NC}"
echo -e "${CYAN}════════════════════════════════════${NC}"

for ((i=0; i<total; i++)); do
    input_file="${audio_files[$i]}"
    idx=$((i+1))

    echo -e "\n${YELLOW}[$idx/$total]${NC} $input_file"

    # Generate output filename
    filename=$(basename "$input_file")
    name="${filename%.*}"; ext="${filename##*.}"
    output_dir=$(dirname "$input_file")

    if [ -w "$output_dir" ]; then
        output_file="${output_dir}/${name}_${speed}x.${ext}"
    else
        output_file="${SCRIPT_DIR}/${name}_${speed}x.${ext}"
        echo -e "${YELLOW}   ⚠ Original directory not writable, using script directory: ${SCRIPT_DIR}${NC}"
    fi

    # Get total duration
    total_dur=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$input_file" 2>/dev/null || echo "0")

    # Temporary progress file
    tmp_dir="${TMPDIR:-/data/data/com.termux/files/usr/tmp}"
    tmp_progress=$(mktemp "$tmp_dir/ffmpeg_progress_XXXXXX")

    # ════════════════════════════════════════════
    # ★★★ Fix: &>/dev/null silences all ffmpeg output
    # ════════════════════════════════════════════
    ffmpeg -i "$input_file" -filter:a "$filter_chain" -codec:v copy \
        "$output_file" -y -progress "$tmp_progress" &>/dev/null &
    ffmpeg_pid=$!

    # Single-line progress monitor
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
                    # Single-line refresh: \r returns to line start, spaces overwrite old content
                    printf "\r  ${YELLOW}Progress [%5.1f%%]  %02d:%02d:%05.1f${NC}  " "${pct}" "${h#-}" "${m#-}" "${s#-}"
                fi
            fi
        fi
        sleep 0.2
    done

    # Clear progress line (overwrite with blank line then newline to avoid residue)
    printf "\r${NC}%-60s\r" ""

    wait "$ffmpeg_pid"
    ffmpeg_exit_code=$?
    rm -f "$tmp_progress"

    # Check result
    if [ $ffmpeg_exit_code -eq 0 ] && [ -f "$output_file" ]; then
        duration_old=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$input_file" 2>/dev/null)
        duration_new=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$output_file" 2>/dev/null)
        echo -e "${GREEN}✅ Done #$idx${NC}"
        echo -e "   Old duration: ${duration_old%.*}s → New duration: ${duration_new%.*}s"
        echo -e "   Output: $output_file"
        success_count=$((success_count + 1))
    else
        echo -e "${RED}❌ Failed #$idx: $input_file${NC}"
        [ $ffmpeg_exit_code -ne 0 ] && echo -e "${RED}   ffmpeg exit code: $ffmpeg_exit_code${NC}"
        fail_count=$((fail_count + 1))
    fi
done

# ---- 7. Summary ----
echo -e "\n${CYAN}════════════════════════════════════${NC}"
echo -e "${CYAN}   Batch processing complete${NC}"
echo -e "${CYAN}════════════════════════════════════${NC}"
echo -e "${GREEN}✅ Successful: $success_count${NC}"
[ $fail_count -gt 0 ] && echo -e "${RED}❌ Failed: $fail_count${NC}"
echo -e "Speed: ${speed}x  |  Total files: $total"
[ $fail_count -gt 0 ] && exit 1
