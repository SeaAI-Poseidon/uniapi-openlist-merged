# All-in-one: uni-api + uni-api-web console + analytics-api + PostgreSQL + nginx
# Altare 单 app 单镜像单对外端口（APP_PORT）。构建时从上游 GitHub 拉源码。
# 可用 build args 固定上游版本：UNI_API_WEB_REF / UNI_API_IMAGE / OPENLIST_IMAGE
ARG UNI_API_IMAGE=docker.io/yym68686/uni-api:latest
ARG OPENLIST_IMAGE=docker.io/openlistteam/openlist:latest

# ---- console 前端静态构建 ----
FROM node:24-alpine AS console-build
ARG UNI_API_WEB_REF=main
RUN apk add --no-cache git
WORKDIR /src
RUN git clone --depth 1 --branch "$UNI_API_WEB_REF" https://github.com/yym68686/uni-api-web.git . \
 && npm ci && npm run build

# ---- analytics-api Go 后端构建 ----
FROM public.ecr.aws/docker/library/golang:1.26-bookworm AS analytics-build
ARG UNI_API_WEB_REF=main
RUN apt-get update && apt-get install -y --no-install-recommends git \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /src
RUN git clone --depth 1 --branch "$UNI_API_WEB_REF" https://github.com/yym68686/uni-api-web.git . \
 && cd analytics-api && go mod download \
 && CGO_ENABLED=0 go build -trimpath -ldflags='-s -w' -o /out/analytics-api .

# ---- uni-api 二进制（直接取官方镜像层，避免 Rust 全量编译）----
FROM ${UNI_API_IMAGE} AS uni-api-src

# ---- OpenList 二进制（官方镜像层）----
FROM ${OPENLIST_IMAGE} AS openlist-src

# ---- Node 运行时（analytics fingerprint 目录需要，与上游运行时镜像一致）----
FROM public.ecr.aws/docker/library/node:24-bookworm-slim AS node-src

# ---- 最终镜像：以 PostgreSQL 官方镜像为底（Debian bookworm，自带 PG16）----
FROM postgres:16-bookworm

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      nginx supervisor gettext-base ca-certificates curl procps \
 && rm -rf /var/lib/apt/lists/* \
 && rm -f /etc/nginx/sites-enabled/default

# 各组件落位
COPY --from=uni-api-src /usr/local/bin/uni-api-front /usr/local/bin/uni-api-front
COPY --from=openlist-src /opt/openlist/openlist /usr/local/bin/openlist
COPY --from=analytics-build /out/analytics-api /app/analytics-api
COPY --from=analytics-build /src/analytics-api/fingerprint /app/fingerprint
COPY --from=node-src /usr/local/bin/node /usr/local/bin/node
COPY --from=console-build /src/dist /usr/share/nginx/html

COPY nginx.conf.template /etc/nginx/nginx.conf.template
COPY supervisord.conf /etc/supervisor/supervisord.conf
COPY entrypoint.sh /entrypoint.sh
COPY patch-openlist.mjs /app/patch-openlist.mjs
COPY config/api.yaml.example /app/api.yaml.example
RUN chmod +x /entrypoint.sh /usr/local/bin/uni-api-front /usr/local/bin/openlist /app/analytics-api \
 && chmod -R a+rwX /app /usr/share/nginx/html \
 && mkdir -p /home/container/data /tmp/nginx \
 && chmod 777 /tmp/nginx /home/container /home/container/data

# 内部端口：uni-api 18001 / analytics 18080 / PG 127.0.0.1:5432，对外只有 APP_PORT
ENV APP_PORT=8000 \
    HOME=/home/container \
    DATA_DIR=/home/container/data \
    PORT=18001 \
    LISTEN_ADDR=127.0.0.1:18080 \
    UNI_API_URL=http://127.0.0.1:18001 \
    ANALYTICS_TIMEZONE=Asia/Shanghai \
    SOURCE_ID=primary \
    FINGERPRINT_CATALOG_SYNC=1 \
    MALLOC_ARENA_MAX=2 \
    UNI_API_RUNTIME=rust

EXPOSE 8000
# OpenList 内部 15244，不对外
# Altare 以 uid 1000 运行；entrypoint/supervisord/nginx/PG 均已适配非 root
RUN echo "app:x:1000:1000::/home/container:/bin/sh" >> /etc/passwd && echo "app:x:1000:" >> /etc/group
USER 1000:1000
ENTRYPOINT ["/entrypoint.sh"]
