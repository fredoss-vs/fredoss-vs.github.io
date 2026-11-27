#!/usr/bin/env bash
# Déploiement de la stack Gitea (postgres, gitea, pgbackup, runner).
# Idempotent : peut être relancé sans risque sur une stack déjà en place.
set -euo pipefail

STACK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$STACK_DIR"

# Noms des conteneurs (doivent correspondre à compose.yml)
PG_CONTAINER="prod_gitea_postgres"
GITEA_CONTAINER="prod_gitea"
RUNNER_CONTAINER="prod_gitea_runner"

RUNNER_CONFIG="runner/config.yaml"
DO_PULL=false

usage() {
  cat <<'EOF'
Usage : ./deploy.sh [--pull] [-h|--help]

  --pull      Télécharge les images (docker compose pull) avant le démarrage
  -h, --help  Affiche cette aide

Étapes :
  1. Vérifie les prérequis et le fichier .env (créé depuis .env.example si absent)
  2. Génère GITEA_SECRET_KEY et GITEA_INTERNAL_TOKEN s'ils ne sont pas définis
  3. Crée le réseau Docker externe "proxy" s'il n'existe pas
  4. Génère runner/config.yaml s'il n'existe pas
  5. Démarre postgres, gitea, pgbackup puis le runner (si un jeton est défini)
EOF
}

log()  { printf '[deploy] %s\n' "$*"; }
warn() { printf '[deploy] ATTENTION : %s\n' "$*" >&2; }
die()  { printf '[deploy] ERREUR : %s\n' "$*" >&2; exit 1; }

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "commande requise introuvable : $1"
}

# Lit une valeur dans .env (KEY=valeur)
env_get() {
  grep -E "^$1=" .env | head -n1 | cut -d= -f2- || true
}

wait_healthy() {
  local container="$1"
  local attempts="${2:-60}"
  local i status

  for ((i=1; i<=attempts; i++)); do
    status="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$container" 2>/dev/null || true)"
    if [[ "$status" == "healthy" || "$status" == "running" ]]; then
      log "$container est $status"
      return 0
    fi
    sleep 2
  done

  warn "délai dépassé en attendant $container (dernier état : ${status:-inconnu})"
  docker ps -a --filter "name=$container"
  log "Logs : docker logs --tail 50 $container"
  return 1
}

ensure_secret() {
  local key="$1"
  local value secret
  value="$(env_get "$key")"
  if [[ -z "$value" || "$value" == replace_with_generated_secret || "$value" == replace_with_generated_token ]]; then
    secret="$(openssl rand -hex 32)"
    if grep -qE "^${key}=" .env; then
      sed -i "s|^${key}=.*|${key}=${secret}|" .env
    else
      printf '%s=%s\n' "$key" "$secret" >> .env
    fi
    log "$key généré"
  fi
}

check_required_vars() {
  local key value missing=()
  for key in POSTGRES_PASSWORD GITEA_DB_NAME GITEA_DB_USER GITEA_DB_PASSWORD GITEA_DOMAIN GITEA_SSH_PORT; do
    value="$(env_get "$key")"
    if [[ -z "$value" || "$value" == "change_me" || "$value" == "<IP_SERVEUR>" ]]; then
      missing+=("$key")
    fi
  done
  if (( ${#missing[@]} > 0 )); then
    die "variables à renseigner dans .env : ${missing[*]}"
  fi
}

# Image du runner telle que déclarée dans compose.yml
runner_image() {
  grep -oE 'docker\.io/gitea/runner:[^[:space:]"]+' compose.yml | head -n1
}

prepare_runner_config() {
  if [[ -d "$RUNNER_CONFIG" ]]; then
    die "$RUNNER_CONFIG est un DOSSIER (créé par Docker). Corrigez avec : docker compose stop runner && sudo rmdir $RUNNER_CONFIG, puis relancez ./deploy.sh"
  fi

  if [[ ! -f "$RUNNER_CONFIG" ]]; then
    local image
    image="$(runner_image)"
    [[ -n "$image" ]] || die "image docker.io/gitea/runner introuvable dans compose.yml"
    mkdir -p "$(dirname "$RUNNER_CONFIG")"
    log "Génération de $RUNNER_CONFIG avec $image"
    docker run --rm --entrypoint gitea-runner "$image" config generate > "$RUNNER_CONFIG"
    warn "adaptez runner.labels dans $RUNNER_CONFIG avant d'enregistrer le runner (voir README, section Gitea Actions)"
  fi
}

wait_runner_registered() {
  local attempts="${1:-30}"
  local i logs

  for ((i=1; i<=attempts; i++)); do
    logs="$(docker logs "$RUNNER_CONTAINER" 2>&1 || true)"
    if grep -q 'declare successfully' <<<"$logs"; then
      log "runner enregistré et connecté à Gitea"
      return 0
    fi
    if grep -qE 'is a directory|registration token not found|Failed to register runner' <<<"$logs"; then
      warn "le runner ne parvient pas à s'enregistrer :"
      grep -E 'is a directory|registration token not found|Failed to register runner' <<<"$logs" | tail -n 3 >&2
      log "Nouveau jeton : docker exec -u git $GITEA_CONTAINER gitea actions generate-runner-token"
      log "Puis : mettre à jour RUNNER_REGISTRATION_TOKEN dans .env et docker compose up -d --force-recreate runner"
      return 1
    fi
    sleep 2
  done

  warn "pas de confirmation d'enregistrement du runner après $((attempts * 2)) s"
  log "Logs : docker logs --tail 30 $RUNNER_CONTAINER"
  return 1
}

# --- Arguments --------------------------------------------------------------

while (( $# > 0 )); do
  case "$1" in
    --pull) DO_PULL=true ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "option inconnue : $1" ;;
  esac
  shift
done

# --- Prérequis --------------------------------------------------------------

need_cmd docker
need_cmd openssl
docker compose version >/dev/null 2>&1 || die "Docker Compose v2 est requis (docker compose)"

if [[ ! -f .env ]]; then
  [[ -f .env.example ]] || die ".env et .env.example sont absents"
  cp .env.example .env
  chmod 600 .env
  log ".env créé depuis .env.example"
fi

ensure_secret "GITEA_SECRET_KEY"
ensure_secret "GITEA_INTERNAL_TOKEN"
check_required_vars

if ! docker network inspect proxy >/dev/null 2>&1; then
  log "Création du réseau externe proxy"
  docker network create proxy >/dev/null
fi

prepare_runner_config

if [[ "$DO_PULL" == true ]]; then
  log "Téléchargement des images"
  docker compose pull
fi

# --- Démarrage --------------------------------------------------------------

log "Démarrage de postgres"
docker compose up -d postgres
wait_healthy "$PG_CONTAINER" 90

log "Démarrage de gitea (premier démarrage ou migrations : plusieurs minutes possibles)"
docker compose up -d gitea
wait_healthy "$GITEA_CONTAINER" 180

log "Démarrage de pgbackup"
docker compose up -d pgbackup

runner_token="$(env_get RUNNER_REGISTRATION_TOKEN)"
runner_ok=true
if [[ -n "$runner_token" && "$runner_token" != "ReplaceAfterFirstGiteaStart" ]]; then
  log "Démarrage du runner"
  docker compose up -d runner
  wait_runner_registered 30 || runner_ok=false
else
  log "Jeton du runner non défini : runner non démarré"
  log "1. docker exec -u git $GITEA_CONTAINER gitea actions generate-runner-token"
  log "2. Renseigner RUNNER_REGISTRATION_TOKEN dans .env"
  log "3. docker compose up -d runner   (ou relancer ./deploy.sh)"
fi

# --- Résumé -----------------------------------------------------------------

log "État de la stack"
docker compose ps

domain="$(env_get GITEA_DOMAIN)"
ssh_port="$(env_get GITEA_SSH_PORT)"
log "Gitea : https://${domain}/gitea/"
log "SSH   : ssh://git@${domain}:${ssh_port}/<utilisateur>/<depot>.git"

if [[ "$runner_ok" != true ]]; then
  exit 1
fi
