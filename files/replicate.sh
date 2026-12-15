#!/bin/sh
# -----------------------------------------------------------------------------
# 在 MySQL 主库与从库之间建立原生复制关系。
# 由 Helm 的 post-install / post-upgrade hook Job 执行，可重复运行：
#   - 复制已在运行时直接跳过（幂等，升级不会打断既有复制）
#   - 首次运行时读取主库 binlog 位点再配置从库
# -----------------------------------------------------------------------------
set -eu

MASTER_HOST="${MASTER_HOST:?MASTER_HOST 未设置}"
SLAVE_HOST="${SLAVE_HOST:?SLAVE_HOST 未设置}"
ROOT_PASSWORD="${MYSQL_ROOT_PASSWORD:?MYSQL_ROOT_PASSWORD 未设置}"
REPL_USER="${REPLICATION_USER:-slave}"
REPL_PASSWORD="${REPLICATION_PASSWORD:?REPLICATION_PASSWORD 未设置}"
WAIT_RETRIES="${WAIT_RETRIES:-60}"
VERIFY_RETRIES="${VERIFY_RETRIES:-30}"
VERIFY_INTERVAL="${VERIFY_INTERVAL:-10}"

mysql_cmd() {
  host="$1"
  shift
  mysql --connect-timeout=5 --batch --skip-column-names -h "$host" -uroot -p"$ROOT_PASSWORD" "$@"
}

# SHOW SLAVE STATUS 必须保留字段名：--skip-column-names 会把它变成只有值，没法按字段解析
slave_status() {
  mysql --connect-timeout=5 --batch -h "$SLAVE_HOST" -uroot -p"$ROOT_PASSWORD" -e "SHOW SLAVE STATUS\G" 2>/dev/null || true
}

wait_for_mysql() {
  host="$1"
  i=0
  while [ "$i" -lt "$WAIT_RETRIES" ]; do
    if mysql_cmd "$host" -e "SELECT 1" >/dev/null 2>&1; then
      echo "[ok] $host 已可连接"
      return 0
    fi
    i=$((i + 1))
    echo "[wait] $host 尚未就绪 ($i/$WAIT_RETRIES)"
    sleep 5
  done
  echo "[error] 等待 $host 超时"
  return 1
}

replication_running() {
  slave_status | tr -d '\r' | awk -F': ' '
    /Slave_IO_Running:/  { io = $2 }
    /Slave_SQL_Running:/ { sql = $2 }
    END { if (io == "Yes" && sql == "Yes") print "yes" }'
}

echo "=== 配置 MySQL 主从复制 ==="
echo "Master: $MASTER_HOST   Slave: $SLAVE_HOST"

wait_for_mysql "$MASTER_HOST"
wait_for_mysql "$SLAVE_HOST"

echo "[step] 创建/确认复制账号 ${REPL_USER}@%"
mysql_cmd "$MASTER_HOST" -e "CREATE USER IF NOT EXISTS '${REPL_USER}'@'%' IDENTIFIED BY '${REPL_PASSWORD}'; GRANT REPLICATION SLAVE ON *.* TO '${REPL_USER}'@'%'; FLUSH PRIVILEGES;"

if [ "$(replication_running)" = "yes" ]; then
  echo "[ok] 从库复制已在运行，跳过重新配置"
  slave_status | grep -E 'Slave_IO_Running|Slave_SQL_Running|Seconds_Behind_Master|Last_Error' || true
  exit 0
fi

echo "[step] 读取主库 binlog 位点"
status="$(mysql_cmd "$MASTER_HOST" -e "FLUSH TABLES WITH READ LOCK; SHOW MASTER STATUS; UNLOCK TABLES;")"
log_file="$(printf '%s\n' "$status" | head -n 1 | awk '{print $1}')"
log_pos="$(printf '%s\n' "$status" | head -n 1 | awk '{print $2}')"
if [ -z "$log_file" ] || [ -z "$log_pos" ]; then
  echo "[error] 无法获取 binlog 位点，请确认主库已开启 log_bin"
  exit 1
fi
echo "[ok] 主库位点: ${log_file}:${log_pos}"

echo "[step] 在从库上配置并启动复制"
mysql_cmd "$SLAVE_HOST" -e "STOP SLAVE; RESET SLAVE ALL; CHANGE MASTER TO MASTER_HOST='${MASTER_HOST}', MASTER_USER='${REPL_USER}', MASTER_PASSWORD='${REPL_PASSWORD}', MASTER_LOG_FILE='${log_file}', MASTER_LOG_POS=${log_pos}, MASTER_CONNECT_RETRY=10, MASTER_RETRY_COUNT=100; START SLAVE;"

i=0
while [ "$i" -lt "$VERIFY_RETRIES" ]; do
  if [ "$(replication_running)" = "yes" ]; then
    echo "[ok] 主从复制建立成功"
  slave_status | grep -E 'Slave_IO_Running|Slave_SQL_Running|Seconds_Behind_Master|Last_Error' || true
    exit 0
  fi
  i=$((i + 1))
  echo "[wait] 复制线程尚未就绪 ($i/$VERIFY_RETRIES)"
  sleep "$VERIFY_INTERVAL"
done

echo "[error] 复制未能启动，以下是从库状态："
  slave_status || true
exit 1
