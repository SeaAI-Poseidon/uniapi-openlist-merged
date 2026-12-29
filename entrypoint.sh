#!/bin/sh
# All-in-one 入口：初始化持久数据 -> 生成 nginx 配置 -> supervisord 拉起全部进程
# 非 root 可跑（Altare uid 1000）：不 chown、不 su，全部进程以当前用户运行，
# 临时文件一律放 /tmp。若以 root 启动（本地 docker 默认），先把数据目录
# 交给 postgres 用户再降权重跑本脚本（PG 拒绝以 root 运行）。
set -eu
echo "[boot] $(date) uid=$(id -u)"

DATA_DIR="${DATA_DIR:-/home/container/data}"
APP_PORT="${APP_PORT:-8000}"
export DATA_DIR APP_PORT
export PGDATA="$DATA_DIR/pgdata"
export HOME="${HOME:-/home/container}"

# 必填密钥（Altare 控制台环境变量填，值不进文件/聊天）
: "${POSTGRES_PASSWORD:?set POSTGRES_PASSWORD (alphanumeric recommended)}"
: "${CONTROL_MASTER_KEY:?set CONTROL_MASTER_KEY (>=32 chars)}"
: "${ADMIN_PASSWORD:?set ADMIN_PASSWORD (12-72 bytes)}"
export ADMIN_USERNAME="${ADMIN_USERNAME:-admin}"
export PUBLIC_ORIGIN="${PUBLIC_ORIGIN:-}"

mkdir -p "$DATA_DIR/openlist" "$DATA_DIR" /tmp/nginx/client_body /tmp/nginx/proxy \
  /tmp/nginx/fastcgi /tmp/nginx/uwsgi /tmp/nginx/scgi

# api.yaml 首次落位（占位模板，真实 Key 哥在控制台文件编辑器填或整文件迁移）
if [ ! -f "$DATA_DIR/api.yaml" ]; then
  cp /app/api.yaml.example "$DATA_DIR/api.yaml"
  echo "[entrypoint] api.yaml 已生成占位模板: $DATA_DIR/api.yaml"
fi

# root 启动时降权到 postgres 用户重跑（数据目录随之改属主）
if [ "$(id -u)" = "0" ]; then
  echo "[entrypoint] root/proot 启动，setpriv 降权到 1000"
  exec setpriv --reuid=1000 --regid=1000 --clear-groups /entrypoint.sh
fi

PGBIN=/usr/lib/postgresql/16/bin

# PostgreSQL 首次初始化（以当前非 root 用户直接跑，socket 放 /tmp）
if [ ! -s "$PGDATA/PG_VERSION" ]; then
  echo "[entrypoint] initdb -> $PGDATA"
  mkdir -p "$PGDATA"
  chmod 700 "$PGDATA"
  # 密码经临时文件传给 initdb，不进进程参数
  PWFILE="$(mktemp)"
  printf '%s' "$POSTGRES_PASSWORD" > "$PWFILE"
  "$PGBIN/initdb" -D "$PGDATA" -U console --pwfile="$PWFILE" --auth=scram-sha-256
  rm -f "$PWFILE"
  # 临时起 PG 建库
  "$PGBIN/pg_ctl" -D "$PGDATA" -o "-c listen_addresses=127.0.0.1 -k /tmp" -w start
  PGPASSWORD="$POSTGRES_PASSWORD" "$PGBIN/createdb" -h 127.0.0.1 -U console console || true
  "$PGBIN/pg_ctl" -D "$PGDATA" -w stop
else
  "$PGBIN/pg_ctl" -D "$PGDATA" -o "-c listen_addresses=127.0.0.1 -k /tmp" -w start || true
  PGPASSWORD="$POSTGRES_PASSWORD" "$PGBIN/createdb" -h 127.0.0.1 -U console console || true
  "$PGBIN/pg_ctl" -D "$PGDATA" -w stop || true
fi
chmod 700 "$PGDATA" || true

# analytics 连库串（密码建议纯字母数字，避免 URL 转义问题）
export CONTROL_DATABASE_URL="postgres://console:${POSTGRES_PASSWORD}@127.0.0.1:5432/console?sslmode=disable"

# OpenList 配置：子路径 site_url + 内部端口（已有 config 只改这两项，不动存储/账号）
export OPENLIST_ADMIN_PASSWORD="${OPENLIST_ADMIN_PASSWORD:-}"
/usr/local/bin/openlist admin set "$OPENLIST_ADMIN_PASSWORD" --data "$DATA_DIR/openlist" || true
node /app/patch-openlist.mjs "$DATA_DIR/openlist/config.json" "${PUBLIC_ORIGIN%/}/openlist" 15244

# nginx 配置注入对外端口（写 /tmp，非 root 可写）
envsubst '${APP_PORT}' < /etc/nginx/nginx.conf.template > /tmp/nginx.conf

echo "[entrypoint] uid=$(id -u) DATA_DIR=$DATA_DIR APP_PORT=$APP_PORT，启动 supervisord"
exec supervisord -c /etc/supervisor/supervisord.conf
