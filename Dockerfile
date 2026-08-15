FROM node:22-alpine AS builder

RUN apk add --no-cache curl build-base && \
    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --default-toolchain stable --target wasm32-unknown-unknown

RUN apk add --no-cache gcompat

ENV PATH="/root/.cargo/bin:${PATH}"

WORKDIR /build
COPY web/ ./web
COPY rust ./rust

WORKDIR /build/web

ENV NEXT_PUBLIC_ENTE_ENDPOINT=ENTE_API_ORIGIN_PLACEHOLDER
ENV NEXT_PUBLIC_ENTE_ALBUMS_ENDPOINT=ENTE_ALBUMS_ORIGIN_PLACEHOLDER
ENV NEXT_PUBLIC_ENTE_PHOTOS_ENDPOINT=ENTE_PHOTOS_ORIGIN_PLACEHOLDER

RUN npm ci

RUN npm run build:photos
RUN npm run build:accounts
RUN npm run build:auth
RUN npm run build:cast
RUN npm run build:share
RUN npm run build:embed
RUN npm run build:paste
RUN npm run build:locker
RUN npm run build:memories


FROM nginx:alpine

WORKDIR /usr/share/nginx/html

COPY --from=builder /build/web/apps/photos/out   /usr/share/ente-original/photos
COPY --from=builder /build/web/apps/accounts/out /usr/share/ente-original/accounts
COPY --from=builder /build/web/apps/auth/out     /usr/share/ente-original/auth
COPY --from=builder /build/web/apps/cast/out     /usr/share/ente-original/cast
COPY --from=builder /build/web/apps/share/out    /usr/share/ente-original/share
COPY --from=builder /build/web/apps/embed/out    /usr/share/ente-original/embed
COPY --from=builder /build/web/apps/paste/out    /usr/share/ente-original/paste
COPY --from=builder /build/web/apps/locker/out   /usr/share/ente-original/locker
COPY --from=builder /build/web/apps/memories/out /usr/share/ente-original/memories

ENV ENTE_API_ORIGIN=http://localhost:8080
ENV ENTE_ALBUMS_ORIGIN=http://localhost:3002
ENV ENTE_PHOTOS_ORIGIN=http://localhost:3000

COPY <<'EOF' /usr/local/bin/ente-entrypoint.sh
#!/bin/sh
set -e

RUNTIME_DIR="/tmp/ente-runtime-$$"
mkdir -p "$RUNTIME_DIR"
cp -r /usr/share/ente-original/* "$RUNTIME_DIR/"

find "$RUNTIME_DIR" -name '*.js' -exec sed -i \
    "s#ENTE_API_ORIGIN_PLACEHOLDER#${ENTE_API_ORIGIN}#g" {} +
find "$RUNTIME_DIR/photos" -name '*.js' -exec sed -i \
    "s#ENTE_ALBUMS_ORIGIN_PLACEHOLDER#${ENTE_ALBUMS_ORIGIN}#g" {} +
find "$RUNTIME_DIR/photos" -name '*.js' -exec sed -i \
    "s#ENTE_PHOTOS_ORIGIN_PLACEHOLDER#${ENTE_PHOTOS_ORIGIN}#g" {} +

cat > /tmp/nginx.conf <<NGINXEOF
pid /tmp/nginx.pid;
worker_processes auto;
events { worker_connections 1024; }
http {
    include       /etc/nginx/mime.types;
    default_type  application/octet-stream;
    sendfile       on;
    keepalive_timeout  65;

    client_body_temp_path /tmp/client_body;
    fastcgi_temp_path     /tmp/fastcgi_temp;
    proxy_temp_path       /tmp/proxy_temp;
    scgi_temp_path        /tmp/scgi_temp;
    uwsgi_temp_path       /tmp/uwsgi_temp;

    server { listen 3000; root $RUNTIME_DIR/photos;   location / { try_files \$uri \$uri.html /index.html; } }
    server { listen 3001; root $RUNTIME_DIR/accounts; location / { try_files \$uri \$uri.html /index.html; } }
    server { listen 3002; root $RUNTIME_DIR/photos;   location / { try_files \$uri \$uri.html /index.html; } }
    server { listen 3003; root $RUNTIME_DIR/auth;     location / { try_files \$uri \$uri.html /index.html; } }
    server { listen 3004; root $RUNTIME_DIR/cast;     location / { try_files \$uri \$uri.html /index.html; } }
    server { listen 3005; root $RUNTIME_DIR/share;    location / { try_files \$uri \$uri.html /index.html; } }
    server { listen 3006; root $RUNTIME_DIR/embed;    location / { try_files \$uri \$uri.html /index.html; } }
    server { listen 3008; root $RUNTIME_DIR/paste;    location / { try_files \$uri \$uri.html /index.html; } }
    server { listen 3009; root $RUNTIME_DIR/locker;   location / { try_files \$uri \$uri.html /index.html; } }
    server { listen 3010; root $RUNTIME_DIR/memories; location / { try_files \$uri \$uri.html /index.html; } }
}
NGINXEOF

exec nginx -c /tmp/nginx.conf -g 'daemon off;'
EOF

RUN sed -i 's/\r$//' /usr/local/bin/ente-entrypoint.sh && \
    chmod +x /usr/local/bin/ente-entrypoint.sh

EXPOSE 3000 3001 3002 3003 3004 3005 3006 3008 3009 3010

ENTRYPOINT ["/usr/local/bin/ente-entrypoint.sh"]