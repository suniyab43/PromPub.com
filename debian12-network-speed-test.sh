#!/usr/bin/env bash
# Debian 12 网络测速脚本
set -euo pipefail

SCRIPT_NAME=$(basename "$0")
DEFAULT_LIST_LIMIT=20
LIST_ONLY=false
LIST_LIMIT=$DEFAULT_LIST_LIMIT
SERVER_ID=""
OUTPUT_MODE="summary"

# ---------- 日志 & 辅助函数 ----------
log_info() {
  printf '[INFO] %s\n' "$1"
}

log_warn() {
  printf '[WARN] %s\n' "$1"
}

log_error() {
  printf '[ERROR] %s\n' "$1" >&2
}

fail() {
  log_error "$1"
  exit 1
}

usage() {
  cat <<EOF
用法: $SCRIPT_NAME [选项]

选项:
  --server ID     指定 Speedtest 服务器 ID 进行测速
  --list          列出可用的服务器（默认显示前 ${DEFAULT_LIST_LIMIT} 个）
  --limit N       与 --list 搭配使用，限制显示服务器数量，0 表示显示全部
  --json          以 JSON 格式输出测速结果
  -h, --help      显示本帮助信息

示例:
  $SCRIPT_NAME
  $SCRIPT_NAME --server 12345
  $SCRIPT_NAME --list --limit 10
EOF
}

require_command() {
  local cmd="$1"
  local hint="${2:-请先安装}" 
  if ! command -v "$cmd" >/dev/null 2>&1; then
    fail "未找到命令: $cmd。$hint"
  fi
}

ensure_speedtest_cli() {
  if command -v speedtest-cli >/dev/null 2>&1; then
    return
  fi

  if [[ "${SKIP_INSTALL:-0}" == "1" ]]; then
    fail "检测到 speedtest-cli 未安装且设置了 SKIP_INSTALL=1，无法继续。"
  fi

  require_command apt-get "该脚本需要 apt-get 来安装 speedtest-cli。"

  local sudo_cmd=""
  if [[ $(id -u) -ne 0 ]]; then
    if command -v sudo >/dev/null 2>&1; then
      sudo_cmd="sudo"
    else
      fail "请以 root 用户运行脚本或预先安装 speedtest-cli。"
    fi
  fi

  log_info "正在安装 speedtest-cli..."
  $sudo_cmd apt-get update
  DEBIAN_FRONTEND=noninteractive $sudo_cmd apt-get install -y speedtest-cli

  if ! command -v speedtest-cli >/dev/null 2>&1; then
    fail "speedtest-cli 安装失败，请手动检查。"
  fi
}

list_servers() {
  log_info "正在获取服务器列表..."
  local output
  if ! output=$(speedtest-cli --list 2>/dev/null); then
    fail "获取服务器列表失败，请稍后重试。"
  fi

  if [[ $LIST_LIMIT -gt 0 ]]; then
    printf '%s\n' "$output" | head -n "$LIST_LIMIT"
  else
    printf '%s\n' "$output"
  fi
}

run_speedtest_json() {
  local cmd=(speedtest-cli --secure --json)
  if [[ -n "$SERVER_ID" ]]; then
    cmd+=(--server "$SERVER_ID")
  fi

  local json
  if ! json="$(${cmd[@]} 2>/dev/null)"; then
    fail "测速失败，请检查网络连接后重试。"
  fi

  printf '%s' "$json"
}

print_summary_from_json() {
  local json="$1"

  if command -v python3 >/dev/null 2>&1; then
    printf '%s\n' "$json" | python3 - <<'PY'
import json
import sys
from datetime import datetime

def format_speed(bits_per_second):
    return f"{bits_per_second / 1_000_000:.2f} Mbps"

def format_bytes(num_bytes):
    units = ["B", "KiB", "MiB", "GiB"]
    size = float(num_bytes)
    for unit in units:
        if size < 1024 or unit == units[-1]:
            return f"{size:.2f} {unit}"
        size /= 1024

try:
    data = json.load(sys.stdin)
except json.JSONDecodeError as exc:
    print(f"解析 JSON 数据失败: {exc}", file=sys.stderr)
    sys.exit(1)

client = data.get("client", {})
server = data.get("server", {})

timestamp = data.get("timestamp")
if timestamp:
    try:
        timestamp = datetime.fromisoformat(timestamp.replace('Z', '+00:00'))
        timestamp_str = timestamp.strftime('%Y-%m-%d %H:%M:%S %Z')
    except ValueError:
        timestamp_str = timestamp
else:
    timestamp_str = "未知"

print("================= 测速结果 =================")
print(f"时间:           {timestamp_str}")
print(f"服务器:         {server.get('name', '未知')} ({server.get('country', '未知')})")
print(f"服务器 ID:      {server.get('id', '未知')}")
print(f"ISP:            {client.get('isp', '未知')}\n")
print(f"Ping 延迟:      {data.get('ping', 0):.2f} ms")
print(f"抖动 (Jitter):  {server.get('latency', 'N/A')}")
print(f"下载速度:       {format_speed(data.get('download', 0))}")
print(f"上传速度:       {format_speed(data.get('upload', 0))}")
print(f"下载流量:       {format_bytes(data.get('bytes_received', 0))}")
print(f"上传流量:       {format_bytes(data.get('bytes_sent', 0))}")
print("============================================")
PY
  else
    log_warn "未找到 python3，改为输出原始 JSON 数据。"
    printf '%s\n' "$json"
  fi
}

# ---------- 参数解析 ----------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --server)
      shift || fail "--server 需要一个参数"
      SERVER_ID="$1"
      ;;
    --list)
      LIST_ONLY=true
      ;;
    --limit)
      shift || fail "--limit 需要一个数字"
      if ! [[ "$1" =~ ^[0-9]+$ ]]; then
        fail "--limit 参数必须为非负整数"
      fi
      LIST_LIMIT="$1"
      ;;
    --json)
      OUTPUT_MODE="json"
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      fail "未知参数: $1"
      ;;
  esac
  shift
done

if [[ "$LIST_ONLY" == true ]]; then
  ensure_speedtest_cli
  if [[ "$OUTPUT_MODE" != "summary" ]]; then
    log_warn "--list 模式仅支持文本输出，忽略 --json 选项。"
  fi
  list_servers
  exit 0
fi

ensure_speedtest_cli

if [[ "$OUTPUT_MODE" == "json" ]]; then
  run_speedtest_json
else
  result_json=$(run_speedtest_json)
  print_summary_from_json "$result_json"
fi
