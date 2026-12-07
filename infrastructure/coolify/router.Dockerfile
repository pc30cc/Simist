# The router image carries its Caddyfile: Coolify does not keep the repository on the host, so a bind mount of a
# repository file would find nothing there.
FROM caddy:2.11.9-alpine
COPY Caddyfile /etc/caddy/Caddyfile
RUN caddy validate --config /etc/caddy/Caddyfile
