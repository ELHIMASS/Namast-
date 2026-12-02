#!/bin/sh
# Synchronisation automatique du site Namasté sur le NAS depuis GitHub.
#
# À planifier toutes les 5 minutes dans le Planificateur de tâches UGOS (ou cron) :
#   sh /chemin/vers/namaste/scripts/sync-nas.sh >> /chemin/vers/namaste/sync.log 2>&1
#
# Fonctionne avec `git` si le dépôt a été cloné, ou automatiquement via
# téléchargement d'archive GitHub si `git` (ou `.git`) est absent du NAS.

set -eu

PATH="/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH:-}"

REPO_OWNER="ELHIMASS"
REPO_NAME="Namast-"
BRANCH="master"

APP_DIR="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$APP_DIR"

# Évite deux reconstructions simultanées si une mise à jour est encore en cours.
LOCK_DIR="/tmp/namaste-sync.lock"
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
  exit 0
fi
trap 'rmdir "$LOCK_DIR" 2>/dev/null || true' EXIT

if docker compose version >/dev/null 2>&1; then
  COMPOSE_CMD="docker compose"
elif command -v docker-compose >/dev/null 2>&1; then
  COMPOSE_CMD="docker-compose"
else
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] Erreur : docker compose introuvable." >&2
  exit 1
fi

reconstruire() {
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] Reconstruction et redémarrage des conteneurs..."
  $COMPOSE_CMD up -d --build
  docker image prune -f >/dev/null 2>&1 || true
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] Site à jour."
}

if command -v git >/dev/null 2>&1 && [ -d .git ]; then
  git fetch origin "$BRANCH" --quiet
  LOCAL_SHA="$(git rev-parse HEAD)"
  REMOTE_SHA="$(git rev-parse "origin/$BRANCH")"

  if [ "$LOCAL_SHA" = "$REMOTE_SHA" ]; then
    exit 0
  fi

  echo "[$(date '+%Y-%m-%d %H:%M:%S')] Mise à jour Git détectée ($LOCAL_SHA -> $REMOTE_SHA)"
  git pull --ff-only origin "$BRANCH"
  reconstruire
  exit 0
fi

# Repli sans git (si git n'est pas installé sur le NAS ou si le dossier a été copié sans .git)
ATOM_URL="https://github.com/${REPO_OWNER}/${REPO_NAME}/commits/${BRANCH}.atom"
TAR_URL="https://github.com/${REPO_OWNER}/${REPO_NAME}/archive/refs/heads/${BRANCH}.tar.gz"
STATE_FILE="$APP_DIR/.last_sync_sha"

if command -v curl >/dev/null 2>&1; then
  ATOM_XML="$(curl -fsSL "$ATOM_URL")"
elif command -v wget >/dev/null 2>&1; then
  ATOM_XML="$(wget -qO- "$ATOM_URL")"
else
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] Erreur : ni git, ni curl/wget disponible." >&2
  exit 1
fi

REMOTE_SHA="$(printf '%s\n' "$ATOM_XML" | sed -n 's/.*Grit::Commit\/\([0-9a-f][0-9a-f]*\).*/\1/p' | head -n 1)"
if [ -z "$REMOTE_SHA" ]; then
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] Impossible de lire le dernier commit sur GitHub." >&2
  exit 1
fi

LAST_SHA=""
if [ -f "$STATE_FILE" ]; then
  LAST_SHA="$(cat "$STATE_FILE")"
fi

if [ "$REMOTE_SHA" = "$LAST_SHA" ]; then
  exit 0
fi

echo "[$(date '+%Y-%m-%d %H:%M:%S')] Mise à jour détectée ($LAST_SHA -> $REMOTE_SHA)"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"; rmdir "$LOCK_DIR" 2>/dev/null || true' EXIT

ARCHIVE="$TMP_DIR/repo.tar.gz"
if command -v curl >/dev/null 2>&1; then
  curl -fsSL "$TAR_URL" -o "$ARCHIVE"
else
  wget -qO "$ARCHIVE" "$TAR_URL"
fi

tar -xzf "$ARCHIVE" -C "$TMP_DIR"
SRC_DIR="$(find "$TMP_DIR" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
if [ -z "$SRC_DIR" ]; then
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] Archive vide ou invalide." >&2
  exit 1
fi

# Copie les fichiers du dépôt sans toucher au .env présent sur le NAS.
cp -a "$SRC_DIR"/. "$APP_DIR"/
reconstruire
printf '%s\n' "$REMOTE_SHA" > "$STATE_FILE"
