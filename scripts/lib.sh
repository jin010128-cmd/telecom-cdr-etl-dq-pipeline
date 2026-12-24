# 公共函数：日志、计时、日期运算
LOG_DIR="${ROOT}/logs"; mkdir -p "$LOG_DIR"
LOG_FILE="${LOG_DIR}/pipeline_$(date +%Y%m%d).log"

log() {  # 用法：log 级别 消息
  local level=$1; shift
  printf '%s [%s] %s\n' "$(date '+%F %T')" "$level" "$*" | tee -a "$LOG_FILE" >&2
}

next_day() { python3 -c "import datetime,sys;print(datetime.date.fromisoformat(sys.argv[1])+datetime.timedelta(days=1))" "$1"; }

date_range() {  # 输出 [start, end] 之间的每一天
  python3 - "$1" "$2" <<'PY'
import datetime, sys
d, e = (datetime.date.fromisoformat(x) for x in sys.argv[1:3])
while d <= e:
    print(d); d += datetime.timedelta(days=1)
PY
}

valid_date() { [[ $1 =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] && python3 -c "import datetime,sys;datetime.date.fromisoformat(sys.argv[1])" "$1" 2>/dev/null; }
