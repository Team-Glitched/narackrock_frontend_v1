#!/bin/sh
# Runs on CT 102 after Jenkins loads the frontend image.
set -eu

tag=${1:?image tag required}
dir=${WEB_DEPLOY_DIR:-/opt/narackrock/web}
bind=${WEB_PROXY_BIND:-10.42.1.2:18080}
wait_timeout=${WAIT_TIMEOUT:-60}
proxy=narackrock-web-proxy
proxy_dir=$dir/proxy
config=$proxy_dir/nginx.conf
inside_config=/etc/narackrock/nginx.conf

install -d -m 0755 "$proxy_dir"
exec 9>"$dir/deploy.lock"
flock -x 9

if [ -f "$config" ]; then
    active=$(sed -n '1s/^# active: //p' "$config")
    case "$active" in
        blue) candidate=green ;;
        green) candidate=blue ;;
        *) echo "Invalid active frontend slot: $active" >&2; exit 1 ;;
    esac
    fallback=narackrock-web-$active
else
    candidate=blue
    fallback=narackrock-web-$candidate
    if docker container inspect narackrock-web-web-1 >/dev/null 2>&1; then
        fallback=narackrock-web-web-1
    fi
fi

docker image inspect "narackrock-web:$tag" >/dev/null
docker network inspect narackrock >/dev/null
replaced=$(docker container inspect --format '{{.Config.Image}}' "narackrock-web-$candidate" 2>/dev/null || true)

compose_slot() {
    image_tag=$1
    shift
    IMAGE_TAG=$image_tag WEB_SLOT=$candidate docker compose --project-name "narackrock-web-$candidate" \
        --project-directory "$dir" --file "$dir/compose-blue-green.yaml" "$@"
}

restore_slot() {
    if [ -n "$replaced" ]; then
        compose_slot "${replaced#narackrock-web:}" up --detach --wait --wait-timeout "$wait_timeout"
    else
        compose_slot "$tag" down
    fi
}

if ! compose_slot "$tag" up --detach --wait --wait-timeout "$wait_timeout"; then
    restore_slot || echo "Failed to restore the inactive frontend slot" >&2
    exit 1
fi

next=$(mktemp "$proxy_dir/config.XXXXXX")
trap 'if [ -f "$next" ]; then unlink "$next"; fi' EXIT
cat > "$next" <<EOF
# active: $candidate
worker_processes 1;
pid /tmp/nginx.pid;
error_log /dev/stderr warn;
events { worker_connections 1024; }
http {
    access_log /dev/stdout;
    resolver 127.0.0.11 valid=5s ipv6=off;
    client_body_temp_path /tmp/client_temp;
    proxy_temp_path /tmp/proxy_temp;
    fastcgi_temp_path /tmp/fastcgi_temp;
    uwsgi_temp_path /tmp/uwsgi_temp;
    scgi_temp_path /tmp/scgi_temp;
    server {
        listen 8080;
        proxy_set_header Host \$http_host;
        set \$frontend narackrock-web-$candidate:8080;
        location = /healthz {
            add_header X-Narackrock-Slot $candidate;
            proxy_pass http://\$frontend;
        }
        location /assets/ {
            proxy_intercept_errors on;
            error_page 404 = @previous_assets;
            proxy_pass http://\$frontend;
        }
        location @previous_assets {
            set \$previous $fallback:8080;
            proxy_pass http://\$previous;
        }
        location / {
            proxy_pass http://\$frontend;
        }
    }
}
EOF
chmod 0644 "$next"

reload_proxy() {
    docker exec "$proxy" nginx -t -c "$inside_config" &&
        docker exec "$proxy" nginx -s reload -c "$inside_config"
}

start_proxy() {
    if docker container inspect "$proxy" >/dev/null 2>&1; then
        docker start "$proxy" >/dev/null
    else
        docker run --detach --restart unless-stopped --name "$proxy" --network narackrock \
            --publish "$bind:8080" --mount "type=bind,src=$proxy_dir,dst=/etc/narackrock,readonly" \
            --read-only --tmpfs /tmp --user 10001:10001 --cap-drop ALL --entrypoint nginx \
            nginx:1.28-alpine -c "$inside_config" -g 'daemon off;' >/dev/null
    fi
}

probe_proxy() {
    attempt=0
    while [ "$attempt" -lt 10 ]; do
        if response=$(docker exec "$proxy" wget -S -T 2 -O /dev/null http://127.0.0.1:8080/healthz 2>&1) &&
            printf '%s\n' "$response" | grep -Fqi "X-Narackrock-Slot: $candidate"; then
            return 0
        fi
        attempt=$((attempt + 1))
        sleep 1
    done
    return 1
}

if [ -f "$config" ]; then
    cp "$config" "$proxy_dir/previous.conf"
    mv "$next" "$config"
    if ! reload_proxy || ! probe_proxy; then
        mv "$proxy_dir/previous.conf" "$config"
        reload_proxy || echo "Failed to reload the previous frontend configuration" >&2
        restore_slot || echo "Failed to restore the inactive frontend slot" >&2
        exit 1
    fi
    unlink "$proxy_dir/previous.conf"
else
    mv "$next" "$config"
    if ! start_proxy || ! probe_proxy; then
        unlink "$config"
        docker stop "$proxy" >/dev/null 2>&1 || true
        restore_slot || echo "Failed to restore the inactive frontend slot" >&2
        exit 1
    fi
fi

case "$replaced" in
    narackrock-web:*)
        if [ "$replaced" != "narackrock-web:$tag" ] &&
            [ -z "$(docker ps -aq --filter "ancestor=$replaced")" ]; then
            docker image rm "$replaced" >/dev/null || true
        fi
        ;;
esac
echo "Frontend slot $candidate is serving narackrock-web:$tag on $bind"
