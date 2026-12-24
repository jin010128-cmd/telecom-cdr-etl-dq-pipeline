#!/usr/bin/env bash
# 通信话单（CDR）日度 ETL 与数据质量监控管道
#
# 用法：
#   ./run_pipeline.sh --date 2013-11-01              处理指定一天
#   ./run_pipeline.sh --start 2013-11-01 --end 2013-11-07
#   ./run_pipeline.sh --next                         增量模式：处理水位线的下一天（供定时任务调用）
# 选项：
#   --source dataverse | kaggle | local:<目录>       数据来源，默认取环境变量 PIPELINE_SOURCE，否则 dataverse
#   --keep-raw                                       处理后保留原始文件（默认删除以节省磁盘）
#
# 退出码：0 成功 / 1 步骤失败 / 2 参数错误 / 3 已有任务在运行 / 5 数据质量严重问题，报表未发布
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"
source config.sh
source scripts/lib.sh

SOURCE="$PIPELINE_SOURCE"; KEEP_RAW=0; MODE=""; START=""; END=""

usage() { sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --date)     MODE=range; START="${2:-}"; END="${2:-}"; shift 2 ;;
    --start)    MODE=range; START="${2:-}"; shift 2 ;;
    --end)      END="${2:-}"; shift 2 ;;
    --next)     MODE=next; shift ;;
    --source)   SOURCE="${2:-}"; shift 2 ;;
    --keep-raw) KEEP_RAW=1; shift ;;
    -h|--help)  usage ;;
    *) log ERROR "未知参数：$1"; usage ;;
  esac
done
[[ -n "$MODE" ]] || usage
if [[ -z "${EXPECTED_INTERVALS:-}" ]]; then
  if [[ "$SOURCE" == kaggle ]]; then EXPECTED_INTERVALS=24; else EXPECTED_INTERVALS=144; fi
fi

trap 'log ERROR "第 ${LINENO} 行命令失败：${BASH_COMMAND}"' ERR

# 同一时间只允许一个任务运行，防止定时任务重叠
exec 9>"${ROOT}/.pipeline.lock"
if ! flock -n 9; then log ERROR "已有任务在运行，本次退出"; exit 3; fi

# 运行前检查
for cmd in python3 curl; do command -v "$cmd" >/dev/null || { log ERROR "缺少命令：$cmd"; exit 1; }; done
python3 -c "import duckdb" 2>/dev/null || { log ERROR "缺少 Python 包 duckdb（pip install -r requirements.txt）"; exit 1; }
mkdir -p data/raw data/staging data/clean data/out reports state

WATERMARK_FILE="state/watermark.txt"
watermark() { [[ -s "$WATERMARK_FILE" ]] && cat "$WATERMARK_FILE" || echo ""; }

if [[ "$MODE" == next ]]; then
  wm="$(watermark)"
  if [[ -z "$wm" ]]; then START="$DATA_FIRST_DAY"; else START="$(next_day "$wm")"; fi
  END="$START"
  if [[ "$START" > "$DATA_LAST_DAY" ]]; then log INFO "水位线 ${wm} 已到数据末尾，无新数据"; exit 0; fi
fi
valid_date "$START" && valid_date "${END:-}" || { log ERROR "日期格式应为 YYYY-MM-DD"; exit 2; }
[[ ! "$END" < "$START" ]] || { log ERROR "结束日期早于开始日期"; exit 2; }

run_step() {  # 用法：run_step 步骤名 SQL文件 日期
  local name=$1 file=$2 d=$3
  local out rc=0
  out=$(python3 scripts/run_sql.py "$file" --date "$d" --root "$ROOT" \
    --expected-squares "$EXPECTED_SQUARES" --expected-intervals "$EXPECTED_INTERVALS" \
    --volume-tolerance "$VOLUME_TOLERANCE" 2>&1) || rc=$?
  while IFS= read -r line; do [[ -n "$line" ]] && log INFO "[$name] $line"; done <<< "$out"
  [[ $rc -eq 0 ]] || log ERROR "[$name] 失败，退出码 $rc"
  return $rc
}

process_date() {
  local d=$1 started run_id status secs
  started=$(date +%s); run_id="$(date +%Y%m%d%H%M%S)_${d}"
  log INFO "========== 开始处理 ${d}（run_id=${run_id}，来源=${SOURCE}）=========="

  # 每一步失败都立即返回，不进入后续步骤
  bash scripts/extract.sh "$d" "$SOURCE"         || return 1
  run_step 1-stage   sql/01_stage.sql     "$d"   || return 1
  run_step 2-clean   sql/02_clean.sql     "$d"   || return 1
  run_step 3-report  sql/03_report.sql    "$d"   || return 1
  run_step 4-dq      sql/04_dq_checks.sql "$d"   || return 1

  # 严重级质量问题：不发布当天报表，只发布质量结果，等人工排查
  local critical
  critical=$(python3 scripts/dq_gate.py "data/out/${d}/dq_results.csv") || return 1
  if [[ "$critical" != "0" ]]; then status=BLOCKED; else status=SUCCESS; fi

  secs=$(( $(date +%s) - started ))
  python3 scripts/publish.py --date "$d" --status "$status" --run-id "$run_id" --seconds "$secs" --source "$SOURCE" --root "$ROOT" || return 1

  [[ $KEEP_RAW -eq 1 ]] || rm -f "data/raw/${d}.txt"

  if [[ "$status" == BLOCKED ]]; then
    log ERROR "${d} 有 ${critical} 项严重级质量问题，报表未发布，见 reports/dq_results.csv"
    return 5
  fi
  # 水位线只前进不后退，补跑历史日期不会影响增量任务
  if [[ -z "$(watermark)" || "$d" > "$(watermark)" ]]; then echo "$d" > "$WATERMARK_FILE"; fi
  log INFO "========== ${d} 完成，用时 ${secs} 秒，水位线=$(watermark) =========="
}

# 逐日处理：函数内部逐步检查返回值（在 || 语境下 set -e 不生效，所以不依赖它）
rc=0
trap - ERR
for d in $(date_range "$START" "$END"); do
  process_date "$d" || { rc=$?; log ERROR "${d} 处理失败（退出码 ${rc}），停止后续日期"; break; }
done

python3 scripts/make_report.py --root "$ROOT" || log WARN "生成 REPORT.md 失败"
exit $rc
