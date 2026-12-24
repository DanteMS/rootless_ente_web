# syntax=docker/dockerfile:1

FROM node:22-alpine AS builder

RUN apk add --no-cache curl build-base gcompat && \
    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain stable --target wasm32-unknown-unknown

ENV PATH="/root/.cargo/bin:${PATH}"

WORKDIR /build
COPY web/ ./web
COPY rust ./rust

WORKDIR /build/web

ENV NEXT_PUBLIC_ENTE_ENDPOINT=ENTE_API_ORIGIN_PLACEHOLDER
ENV NEXT_PUBLIC_ENTE_ALBUMS_ENDPOINT=ENTE_ALBUMS_ORIGIN_PLACEHOLDER
ENV NEXT_PUBLIC_ENTE_PHOTOS_ENDPOINT=ENTE_PHOTOS_ORIGIN_PLACEHOLDER

RUN --mount=type=cache,target=/root/.npm npm ci

RUN --mount=type=cache,target=/root/.cargo/registry --mount=type=cache,target=/root/.cargo/git npm run build:photos
RUN --mount=type=cache,target=/root/.cargo/registry --mount=type=cache,target=/root/.cargo/git npm run build:accounts
RUN --mount=type=cache,target=/root/.cargo/registry --mount=type=cache,target=/root/.cargo/git npm run build:auth
RUN --mount=type=cache,target=/root/.cargo/registry --mount=type=cache,target=/root/.cargo/git npm run build:cast
RUN --mount=type=cache,target=/root/.cargo/registry --mount=type=cache,target=/root/.cargo/git npm run build:share
RUN --mount=type=cache,target=/root/.cargo/registry --mount=type=cache,target=/root/.cargo/git npm run build:embed
RUN --mount=type=cache,target=/root/.cargo/registry --mount=type=cache,target=/root/.cargo/git npm run build:paste
RUN --mount=type=cache,target=/root/.cargo/registry --mount=type=cache,target=/root/.cargo/git npm run build:locker
RUN --mount=type=cache,target=/root/.cargo/registry --mount=type=cache,target=/root/.cargo/git npm run build:memories

# Collect the built apps and index the .js files that carry runtime origin placeholders.
RUN mkdir -p /build/ente-original \
    && cp -r apps/photos/out /build/ente-original/photos \
    && cp -r apps/accounts/out /build/ente-original/accounts \
    && cp -r apps/auth/out /build/ente-original/auth \
    && cp -r apps/cast/out /build/ente-original/cast \
    && cp -r apps/share/out /build/ente-original/share \
    && cp -r apps/embed/out /build/ente-original/embed \
    && cp -r apps/paste/out /build/ente-original/paste \
    && cp -r apps/locker/out /build/ente-original/locker \
    && cp -r apps/memories/out /build/ente-original/memories \
    && chmod -R a+rX /build/ente-original \
    && cd /build/ente-original \
    && find . -type f -name '*.js' -exec grep -lE 'ENTE_(API|ALBUMS|PHOTOS)_ORIGIN_PLACEHOLDER' {} + \
       | sed 's|^\./||' | LC_ALL=C sort > .placeholders.txt \
    && test -s .placeholders.txt

COPY <<'EOF' /build/ente-entrypoint.rs
use std::env;
use std::fs;
use std::io::{self, BufRead};
use std::os::unix::process::CommandExt;
use std::path::Path;
use std::process::Command;

const ORIGINAL: &str = "/usr/share/ente-original";
const RUNTIME: &str = "/tmp/ente-runtime";

fn env_or(key: &str, default: &str) -> String {
    match env::var(key) {
        Ok(v) if !v.is_empty() => v,
        _ => default.to_string(),
    }
}

fn main() {
    if let Err(e) = prepare() {
        eprintln!("ente-entrypoint: {e}");
        std::process::exit(1);
    }
    let err = Command::new("nginx")
        .args(["-c", "/etc/nginx/nginx.conf", "-g", "daemon off;"])
        .exec();
    eprintln!("ente-entrypoint: failed to exec nginx: {err}");
    std::process::exit(1);
}

fn prepare() -> io::Result<()> {
    let api = env_or("ENTE_API_ORIGIN", "http://localhost:8080");
    let albums = env_or("ENTE_ALBUMS_ORIGIN", "http://localhost:3002");
    let photos = env_or("ENTE_PHOTOS_ORIGIN", "http://localhost:3000");

    let _ = fs::remove_dir_all(RUNTIME);
    fs::create_dir_all(RUNTIME)?;

    let manifest = fs::File::open(format!("{ORIGINAL}/.placeholders.txt"))?;
    for line in io::BufReader::new(manifest).lines() {
        let rel = line?;
        let rel = rel.trim();
        if rel.is_empty() || rel.starts_with('/') || rel.split('/').any(|c| c == "..") {
            continue;
        }
        let mut content = fs::read_to_string(format!("{ORIGINAL}/{rel}"))?;
        content = content.replace("ENTE_API_ORIGIN_PLACEHOLDER", &api);
        if rel.starts_with("photos/") {
            content = content.replace("ENTE_ALBUMS_ORIGIN_PLACEHOLDER", &albums);
            content = content.replace("ENTE_PHOTOS_ORIGIN_PLACEHOLDER", &photos);
        }
        let dest = format!("{RUNTIME}/{rel}");
        if let Some(parent) = Path::new(&dest).parent() {
            fs::create_dir_all(parent)?;
        }
        fs::write(&dest, content)?;
    }
    Ok(())
}
EOF

# Fully static musl binary (amd64 and arm64), runs on zero-shell dhi.io/nginx.
RUN rustc -O -C target-feature=+crt-static -C strip=symbols -o /build/ente-entrypoint /build/ente-entrypoint.rs \
    && chmod 755 /build/ente-entrypoint


FROM dhi.io/nginx:1-debian13

COPY --from=builder --chown=65532:65532 /build/ente-original /usr/share/ente-original
COPY --from=builder --chown=65532:65532 /build/ente-entrypoint /usr/local/bin/ente-entrypoint

COPY --chown=65532:65532 <<'EOF' /etc/nginx/nginx.conf
pid /tmp/nginx.pid;
worker_processes auto;
error_log /dev/stderr warn;

events {
    worker_connections 1024;
}

http {
    include /etc/nginx/mime.types;
    default_type application/octet-stream;
    access_log /dev/stdout;

    sendfile on;
    keepalive_timeout 65;

    gzip on;
    gzip_types text/plain text/css application/javascript application/json application/wasm image/svg+xml;

    client_body_temp_path /tmp/client_body;
    fastcgi_temp_path     /tmp/fastcgi_temp;
    proxy_temp_path       /tmp/proxy_temp;
    scgi_temp_path        /tmp/scgi_temp;
    uwsgi_temp_path       /tmp/uwsgi_temp;

    server {
        listen 3000;
        root /tmp/ente-runtime/photos;
        location / { try_files $uri @orig_photos; }
        location @orig_photos {
            root /usr/share/ente-original/photos;
            try_files $uri $uri.html /index.html;
        }
    }

    server {
        listen 3001;
        root /tmp/ente-runtime/accounts;
        location / { try_files $uri @orig_accounts; }
        location @orig_accounts {
            root /usr/share/ente-original/accounts;
            try_files $uri $uri.html /index.html;
        }
    }

    server {
        listen 3002;
        root /tmp/ente-runtime/photos;
        location / { try_files $uri @orig_photos; }
        location @orig_photos {
            root /usr/share/ente-original/photos;
            try_files $uri $uri.html /index.html;
        }
    }

    server {
        listen 3003;
        root /tmp/ente-runtime/auth;
        location / { try_files $uri @orig_auth; }
        location @orig_auth {
            root /usr/share/ente-original/auth;
            try_files $uri $uri.html /index.html;
        }
    }

    server {
        listen 3004;
        root /tmp/ente-runtime/cast;
        location / { try_files $uri @orig_cast; }
        location @orig_cast {
            root /usr/share/ente-original/cast;
            try_files $uri $uri.html /index.html;
        }
    }

    server {
        listen 3005;
        root /tmp/ente-runtime/share;
        location / { try_files $uri @orig_share; }
        location @orig_share {
            root /usr/share/ente-original/share;
            try_files $uri $uri.html /index.html;
        }
    }

    server {
        listen 3006;
        root /tmp/ente-runtime/embed;
        location / { try_files $uri @orig_embed; }
        location @orig_embed {
            root /usr/share/ente-original/embed;
            try_files $uri $uri.html /index.html;
        }
    }

    server {
        listen 3008;
        root /tmp/ente-runtime/paste;
        location / { try_files $uri @orig_paste; }
        location @orig_paste {
            root /usr/share/ente-original/paste;
            try_files $uri $uri.html /index.html;
        }
    }

    server {
        listen 3009;
        root /tmp/ente-runtime/locker;
        location / { try_files $uri @orig_locker; }
        location @orig_locker {
            root /usr/share/ente-original/locker;
            try_files $uri $uri.html /index.html;
        }
    }

    server {
        listen 3010;
        root /tmp/ente-runtime/memories;
        location / { try_files $uri @orig_memories; }
        location @orig_memories {
            root /usr/share/ente-original/memories;
            try_files $uri $uri.html /index.html;
        }
    }
}
EOF

ENV ENTE_API_ORIGIN=http://localhost:8080
ENV ENTE_ALBUMS_ORIGIN=http://localhost:3002
ENV ENTE_PHOTOS_ORIGIN=http://localhost:3000

USER 65532:65532

EXPOSE 3000 3001 3002 3003 3004 3005 3006 3008 3009 3010

ENTRYPOINT ["/usr/local/bin/ente-entrypoint"]
