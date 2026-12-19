#!/bin/sh
# Menjalankan seluruh sistem lewat Docker Compose dengan kredensial dari
# environment (di CI: GitHub Secrets), lalu memastikan login lewat frontend
# berhasil sebelum image dipublikasikan.
set -eu

: "${APP_KEY:?APP_KEY belum diisi (GitHub Secret)}"
: "${DB_PASSWORD:?DB_PASSWORD belum diisi (GitHub Secret)}"
: "${SEED_USER_PASSWORD:?SEED_USER_PASSWORD belum diisi (GitHub Secret)}"

FRONTEND_PORT="${FRONTEND_PORT:-8081}"
PROJECT="${SMOKE_PROJECT:-smoke}"
SEED_USER_EMAIL="${SEED_USER_EMAIL:-admin@example.com}"

ENV_FILE="$(mktemp)"
compose() { docker compose -p "$PROJECT" --env-file "$ENV_FILE" "$@"; }

cleanup() {
  compose down -v >/dev/null 2>&1 || true
  rm -f "$ENV_FILE"
}
trap cleanup EXIT

# File env sementara ini hanya ada di mesin yang menjalankan skrip.
cat > "$ENV_FILE" <<EOT
APP_KEY=$APP_KEY
DB_DATABASE=jadwalku
DB_USERNAME=jadwalku
DB_PASSWORD=$DB_PASSWORD
SEED_USER_EMAIL=$SEED_USER_EMAIL
SEED_USER_PASSWORD=$SEED_USER_PASSWORD
FRONTEND_PORT=$FRONTEND_PORT
GRAFANA_ADMIN_PASSWORD=$(head -c 12 /dev/urandom | od -An -tx1 | tr -d ' \n')
EOT

# Hanya layanan aplikasi; layanan pemantau tidak diperlukan untuk smoke test.
compose up -d --build db backend frontend

# Port backend tidak dibuka ke host, jadi pengecekan dilakukan dari dalam container.
echo "Menunggu backend siap..."
ready=0
for _ in $(seq 1 60); do
  if compose exec -T backend curl -fsS http://localhost:8000/up >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 2
done

if [ "$ready" -ne 1 ]; then
  echo "Backend tidak siap dalam batas waktu." >&2
  compose logs >&2
  exit 1
fi

echo "Uji login lewat frontend (Nginx -> Laravel -> PostgreSQL)..."
if ! curl -fsS -X POST "http://localhost:${FRONTEND_PORT}/api/login" \
  -H 'Accept: application/json' -H 'Content-Type: application/json' \
  -d "{\"email\":\"${SEED_USER_EMAIL}\",\"password\":\"${SEED_USER_PASSWORD}\"}" \
  | grep -q '"token"'; then
  echo "Login gagal." >&2
  compose logs >&2
  exit 1
fi

echo "Smoke test lulus."
