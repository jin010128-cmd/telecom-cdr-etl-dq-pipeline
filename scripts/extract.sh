#!/usr/bin/env bash
# 抽取：把某一天的原始话单文件放到 data/raw/<日期>.txt
# 用法：extract.sh <日期> <dataverse | local:目录>
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/config.sh"; source "$ROOT/scripts/lib.sh"

d=$1; source=$2
out="$ROOT/data/raw/${d}.txt"; tmp="${out}.part"
mkdir -p "$ROOT/data/raw"

if [[ -s "$out" ]]; then log INFO "[extract] ${d} 原始文件已存在，跳过下载"; exit 0; fi

normalize() {  # 统一成纯文本：自动识别 zip / gzip / 文本
  local f=$1 magic
  magic=$(head -c 2 "$f" | od -An -tx1 | tr -d ' \n')
  case "$magic" in
    504b) log INFO "[extract] 识别为 zip，解压"; unzip -p "$f" > "${f}.txt" && mv "${f}.txt" "$f" ;;
    1f8b) log INFO "[extract] 识别为 gzip，解压"; gzip -dc "$f" > "${f}.txt" && mv "${f}.txt" "$f" ;;
  esac
}

case "$source" in
  local:*)
    dir="${source#local:}"
    src=$(ls "$dir"/*"${d}"* 2>/dev/null | head -1 || true)
    [[ -n "$src" ]] || { log ERROR "[extract] 本地目录 ${dir} 中没有 ${d} 的文件"; exit 1; }
    cp "$src" "$tmp"
    ;;
  dataverse)
    meta=$(python3 "$ROOT/scripts/resolve_file.py" "$d") || { log ERROR "[extract] 在数据集文件列表中找不到 ${d}"; exit 1; }
    read -r file_id file_name expected_size <<< "$meta"
    log INFO "[extract] 下载 ${file_name}（id=${file_id}，预期 ${expected_size} 字节）"
    # --retry-all-errors：网络抖动或服务端 5xx 都重试；--fail：HTTP 错误时返回非零
    curl --fail --location --silent --show-error \
         -A "${HTTP_USER_AGENT:-Mozilla/5.0 (compatible; cdr-etl-pipeline/1.0)}" \
         --retry "$DOWNLOAD_RETRIES" --retry-delay 10 --retry-all-errors \
         --connect-timeout 30 --max-time 1800 \
         -o "$tmp" "${DATAVERSE_URL}/api/access/datafile/${file_id}?format=original"
    actual=$(stat -c %s "$tmp")
    if [[ "$expected_size" != "NA" && "$actual" != "$expected_size" ]]; then
      log ERROR "[extract] 文件大小不一致：实际 ${actual}，预期 ${expected_size}，可能下载不完整"
      rm -f "$tmp"; exit 1
    fi
    ;;
  *) log ERROR "[extract] 未知数据来源：${source}"; exit 1 ;;
esac

normalize "$tmp"
lines=$(wc -l < "$tmp")
[[ "$lines" -gt 0 ]] || { log ERROR "[extract] 文件为空"; rm -f "$tmp"; exit 1; }
mv "$tmp" "$out"   # 写完再改名，避免中途失败留下半个文件
log INFO "[extract] ${d} 完成：${lines} 行，$(du -h "$out" | cut -f1)"
