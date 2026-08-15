# Rootless Ente Web
Weekly builds, in sync with the official ones.

An example of `compose.yml`:
```
  ente_web:
    container_name: ente_web
    security_opt:
      - no-new-privileges:true
    cap_drop:
      - ALL
    networks:
      - ente
    user: 2000:2000
    environment:
      - ENTE_API_ORIGIN=https://api-ente.example.com
      - ENTE_ALBUMS_ORIGIN=https://albums-ente.example.com
      - ENTE_PHOTOS_ORIGIN=https://ente.example.com
    ports:
      - 3000:3000 # Photos
      - 3001:3001 # Accounts
      - 3002:3002 # Albums
      - 3003:3003 # Auth
      - 3004:3004 # Cast
      - 3005:3005 # Public Locker
      - 3006:3006 # Embed
      - 3008:3008 # Paste
      - 3009:3009 # Locker
      - 3010:3010 # Memories
    read_only: true
    tmpfs: 
      - /tmp:rw,noexec,nosuid,nodev
    image: ghcr.io/dantems/rootless_ente_web/ente-web:latest
```