FROM nginxinc/nginx-unprivileged:1.30.6-alpine3.24-slim
USER root
RUN apk upgrade --no-cache \
    && apk add --no-cache 'nginx>=1.30.9-r0'
USER 101
COPY --chown=101:101 index.html /usr/share/nginx/html/index.html
COPY nginx.conf /etc/nginx/conf.d/default.conf
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 CMD wget -q -O /dev/null http://127.0.0.1:8080/health || exit 1
