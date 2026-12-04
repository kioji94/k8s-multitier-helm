FROM nginxinc/nginx-unprivileged:1.27-alpine

# Static UI
COPY html/ /usr/share/nginx/html/
# Template -> /etc/nginx/conf.d/default.conf at start-up (envsubst of env vars)
COPY default.conf.template /etc/nginx/templates/default.conf.template

ENV BACKEND_HOST=backend BACKEND_PORT=8000
EXPOSE 8080
