#!/usr/bin/env bash
# 性能对比：旧版日报 SQL（直接查原始文本）vs 重构后的分层管道（原始层 → 清洗层 → 报表层）
# 用法：./scripts/benchmark.sh <日期> [重复次数，默认 3]
# 前提：data/raw/<日期>.txt 存在（运行管道时加 --keep-raw，或先执行 scripts/extract.sh）
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; cd "$ROOT"
source config.sh; source scripts/lib.sh
d=$1; n=${2:-3}
[[ -s "data/raw/${d}.txt" ]] || { log ERROR "缺少 data/raw/${d}.txt"; exit 1; }
mkdir -p data/staging data/clean data/out reports
out="reports/benchmark.csv"
[[ -s "$out" ]] || echo "date,version,run,seconds,raw_rows" > "$out"
rows=$(wc -l < "data/raw/${d}.txt")
args=(--date "$d" --root "$ROOT" --expected-squares "$EXPECTED_SQUARES" --quiet)

timeit() {  # 计时；被测命令失败时整个脚本退出，避免记录无效耗时
  local t0 t1; t0=$(date +%s.%N)
  "$@" >/dev/null || { log ERROR "[benchmark] 命令失败：$*"; exit 1; }
  t1=$(date +%s.%N); python3 -c "print(round($t1-$t0,2))"
}

for i in $(seq 1 "$n"); do
  s=$(timeit python3 scripts/run_sql.py sql/legacy/report_legacy.sql "${args[@]}")
  echo "${d},legacy,${i},${s},${rows}" >> "$out"; log INFO "[benchmark] 旧版 第 ${i} 次：${s} 秒"
  s=$(timeit bash -c "python3 scripts/run_sql.py sql/01_stage.sql ${args[*]} && python3 scripts/run_sql.py sql/02_clean.sql ${args[*]} && python3 scripts/run_sql.py sql/03_report.sql ${args[*]}")
  echo "${d},refactored,${i},${s},${rows}" >> "$out"; log INFO "[benchmark] 重构后 第 ${i} 次：${s} 秒"
done

# 结果一致性：两种写法输出的三张表必须完全相同
python3 - "$d" <<'PY'
import csv, sys
d = sys.argv[1]; base = f"data/out/{d}"
ok = True
for t in ["daily_kpi", "hourly_kpi", "top_grids"]:
    a = list(csv.reader(open(f"{base}/{t}.csv"))); b = list(csv.reader(open(f"{base}/legacy_{t}.csv")))
    same = a == b; ok &= same
    print(f"{t}: {'一致' if same else '不一致'}（{len(a) - 1} 行）")
rows = [r for r in csv.DictReader(open("reports/benchmark.csv")) if r["date"] == d]
med = lambda v: sorted(v)[len(v) // 2]
old = med([float(r["seconds"]) for r in rows if r["version"] == "legacy"])
new = med([float(r["seconds"]) for r in rows if r["version"] == "refactored"])
print(f"中位耗时：旧版 {old} 秒，重构后 {new} 秒，提速 {old / new:.1f} 倍")
sys.exit(0 if ok else 1)
PY
