#!/usr/bin/env bash
# Run from the WSL account which owns the existing Horizon installation.
set -Eeuo pipefail
umask 077
cd "$(dirname "$0")/.."
root=$PWD
app=${HORIZON_REPO:-"$HOME/dev/horizon"}
ref=197b300755afbc4949be95a7b7f7be449409a35c
dir="$root/data/horizon"
mkdir -p "$dir" "$root/backups/horizon"
chmod 700 "$dir" "$root/backups/horizon"
exec 9>"$dir/deploy.lock"
flock -n 9 || { echo "Une opération Horizon est en cours." >&2; exit 1; }
export HORIZON_UID HORIZON_GID
HORIZON_UID=$(id -u)
HORIZON_GID=$(id -g)
dc=(docker compose -f compose.yaml --profile horizon --profile horizon-sheets --profile horizon-quotes --profile horizon-dvf)
lab(){ "${dc[@]}" "$@"; }
fail(){ echo "$*" >&2; exit 1; }
dev(){
  (cd "$app"; export SYNC_UID="$HORIZON_UID" SYNC_GID="$HORIZON_GID"
   docker compose -p horizon-dev -f compose.yaml -f compose.dev.yaml -f compose.sync.yaml --profile sheets --profile quotes --profile dvf "$@")
}
workers=()
original=()
read_state(){
  mapfile -t original < "$dir/dev-services"
  workers=()
  for s in "${original[@]}"; do
    case "$s" in sync|quotes|dvf) workers+=("horizon-$s");; esac
  done
}
check_web(){
  local path code
  for path in / /api/health; do
    code=$(curl -sS --max-time 8 -o /dev/null -w '%{http_code}' "http://127.0.0.1:8083$path")
    [[ $code == 403 ]] || fail "Accès direct inattendu ($code)."
    code=$(curl -sS --max-time 8 -o /dev/null -w '%{http_code}' -H 'X-Real-IP: 192.168.1.2' -H 'X-Forwarded-Proto: https' "http://127.0.0.1:8083$path")
    [[ $code == 401 ]] || fail "Authentification absente ($code)."
  done
  echo "Horizon répond sur 127.0.0.1:8083. Accès direct refusé, mot de passe requis via NPM."
}
password(){
  local one two
  read -r -s -p "Nouveau mot de passe pour horizon (14 caractères minimum) : " one
  echo
  read -r -s -p "Confirmation : " two
  echo
  [[ $one == "$two" && ${#one} -ge 14 ]] || fail "Vérifie la confirmation et la longueur."
  { printf 'horizon:'; printf '%s\n' "$one" | openssl passwd -6 -stdin; } > "$dir/htpasswd.tmp"
  chmod 644 "$dir/htpasswd.tmp"
  mv "$dir/htpasswd.tmp" "$dir/htpasswd"
}
start(){
  lab up -d --wait --wait-timeout 180 --no-build --pull never horizon-api horizon-web "${workers[@]}"
  check_web
}
rollback(){
  lab stop horizon-web "${workers[@]}" horizon-api horizon-db || return 1
  dev start "${original[@]}" || return 1
  echo "Ancienne pile redémarrée. Les données des deux volumes restent distinctes."
}
case "${1:-status}" in
  install|resume)
    [[ ! -e "$dir/migrated" ]] || fail "Installation déjà effectuée. Utilise status ou start."
    [[ -d "$app" && -f "$app/.env" ]] || fail "Dépôt Horizon ou .env absent dans $app."
    git -C "$app" cat-file -e "$ref^{commit}" || fail "Récupère la branche feat/fin-09a-foyer dans $app."
    [[ $(git -C "$app" rev-parse HEAD) == "$ref" ]] || fail "La version locale diffère de FIN-09A. Vérifie le dépôt avant la copie."
    [[ -z $(git -C "$app" status --porcelain --untracked-files=no) ]] || fail "Modifications locales sur des fichiers suivis. Vérifie-les avant l’installation."
    lab config --quiet
    docker compose version
    dev ps --services --status running > "$dir/dev-services"
    grep -qx db "$dir/dev-services" || fail "Base horizon-dev non démarrée."
    grep -qx api "$dir/dev-services" || fail "API horizon-dev non démarrée."
    read_state
    revision=$(dev exec -T api python -m alembic current)
    [[ $revision == *0014_household* ]] || fail "Version de la base différente de FIN-09A."
    if [[ ! -f "$dir/db.env" ]]; then
      printf 'POSTGRES_DB=horizon\nPOSTGRES_USER=horizon\nPOSTGRES_PASSWORD=%s\n' "$(openssl rand -hex 32)" > "$dir/db.env"
    fi
    [[ -s "$dir/htpasswd" ]] || password
    mkdir -p "$dir/src"
    # Only tracked application sources need to be readable by the runtime UID.
    git -C "$app" archive "$ref" backend frontend | (umask 022; tar -xf - -C "$dir/src")
    chmod -R a+rX "$dir/src/backend" "$dir/src/frontend"
    lab build horizon-api horizon-web
    lab run --rm --no-deps horizon-api python -m alembic heads
    lab run --rm --no-deps horizon-api python -c 'import app.main'
    lab run --rm --no-deps horizon-web nginx -t
    lab up -d --wait horizon-db
    db=(exec -T horizon-db)
    tables=$(lab "${db[@]}" psql -U horizon -d horizon -Atc "SELECT count(*) FROM pg_tables WHERE schemaname='public'")
    target=horizon
    if [[ $tables != 0 ]]; then
      [[ $1 == resume ]] || fail "Base cible non vide, aucune donnée remplacée."
      running=$(lab ps --services --status running)
      if grep -E '^horizon-(web|api|sync|quotes|dvf)$' <<< "$running"; then
        fail "Des services Horizon sont actifs. Reprise annulée."
      fi
      current=$(lab "${db[@]}" psql -U horizon -d horizon -Atc 'SELECT version_num FROM alembic_version')
      [[ $current == 0014_household ]] || fail "Révision cible inattendue."
      lab run --rm --no-deps horizon-api python -m alembic current
      stamp=$(date +%Y%m%d%H%M%S)
      target=horizon_stage_$stamp
      previous=horizon_previous_$stamp
      lab "${db[@]}" createdb -U horizon "$target"
    fi
    dump="$root/backups/horizon/fin09a-$(date +%Y%m%d-%H%M%S).dump"
    writers=()
    for s in "${original[@]}"; do
      if [[ $s != db ]]; then writers+=("$s"); fi
    done
    trap 'echo "Échec de la bascule. Retour au développement." >&2; rollback || echo "Vérifie les conteneurs Horizon." >&2' EXIT
    dev stop "${writers[@]}"
    dev exec -T db sh -ec 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc --no-owner --no-acl' > "$dump"
    lab "${db[@]}" pg_restore --single-transaction --exit-on-error --no-owner --no-acl -U horizon -d "$target" < "$dump"
    if [[ $target != horizon ]]; then
      version=$(lab "${db[@]}" psql -U horizon -d "$target" -Atc 'SELECT version_num FROM alembic_version')
      [[ $version == 0014_household ]] || fail "Copie inattendue."
      lab "${db[@]}" psql -X -v ON_ERROR_STOP=1 -U horizon -d postgres -c \
        "BEGIN; ALTER DATABASE horizon RENAME TO $previous; ALTER DATABASE $target RENAME TO horizon; COMMIT;"
      echo "Copie précédente conservée sous $previous."
    fi
    lab run --rm --no-deps horizon-api python -m alembic upgrade head
    dev stop db
    start
    printf '%s\n' "$ref" > "$dir/migrated"
    trap - EXIT
    echo "Copie terminée. Sauvegarde privée : $dump"
    ;;
  status) lab ps -a horizon-db horizon-api horizon-web horizon-sync horizon-quotes horizon-dvf; check_web ;;
  start)
    [[ -f "$dir/migrated" ]] || fail "Installation non terminée."
    active=$(dev ps --services --status running)
    [[ -z "$active" ]] || fail "Arrête horizon-dev avant de reprendre."
    read_state
    start ;;
  password) [[ -f "$dir/migrated" ]] || fail "Installation non terminée."; lab ps --services --status running | grep -x horizon-web >/dev/null || fail "Horizon doit tourner." ; password; lab up -d --no-build --no-deps --force-recreate horizon-web; check_web ;;
  rollback)
    [[ -s "$dir/dev-services" ]] || fail "Aucun état de départ."
    read_state
    rollback ;;
  *) fail "Utilisation : bash scripts/horizon.sh install|resume|status|start|password|rollback" ;;
esac
