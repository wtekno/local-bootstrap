#!/usr/bin/env bash
# Set up far-edge GitOps on this box: runs doco-cd (https://github.com/kimdre/doco-cd),
# which watches wtekno/local-gitops (folder far-edge/) and runs `docker compose up`
# for whatever is committed there. Private repo and private ghcr.io images are
# supported: the script asks for tokens on first setup.
#
# Needs Docker + compose (run bootstrap.sh first). Safe to re-run: settings are
# rewritten, saved tokens are kept, doco-cd is updated in place.
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/wtekno/local-bootstrap/main/raspi-ubuntu-dev/far-edge-gitops.sh | bash
#
# Options (environment variables):
#   GITOPS_REPO      repo of compose stacks (default: wtekno/local-gitops)
#   GITOPS_PATH      folder in that repo to deploy (default: far-edge; empty = use the repo's .doco-cd.yml)
#   GITOPS_BRANCH    branch to deploy (default: main)
#   GITOPS_INTERVAL  poll interval in seconds (default: 60)
#   GITOPS_TOKEN     GitHub token for a private repo (asked for if missing)
#   GHCR_TOKEN       token for private ghcr.io images (asked for on first setup)
#   GITOPS_DIR       where doco-cd's files live (default: ~/doco-cd)
#   DOCO_CD_VERSION  doco-cd image version (default: 0.143.0)

set -euo pipefail

log()  { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
ok()   { printf '    \033[32m✓\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31mError: %s\033[0m\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

DOCO_CD_VERSION="${DOCO_CD_VERSION:-0.143.0}"
GITOPS_DIR="${GITOPS_DIR:-$HOME/doco-cd}"
GITOPS_REPO="${GITOPS_REPO-wtekno/local-gitops}"
GITOPS_PATH="${GITOPS_PATH-far-edge}"
GITOPS_BRANCH="${GITOPS_BRANCH:-main}"
GITOPS_INTERVAL="${GITOPS_INTERVAL:-60}"

dk() { if docker info >/dev/null 2>&1; then docker "$@"; else sudo docker "$@"; fi; }
has_tty() { (exec </dev/tty) 2>/dev/null; }
ask_secret() {  # ask_secret "prompt" -> prints answer (empty if no terminal)
  local ans=""
  if has_tty; then
    printf '    %s' "$1" > /dev/tty
    IFS= read -rs ans < /dev/tty || true
    echo > /dev/tty
  fi
  printf '%s' "$ans"
}

step_gitops() {
  log "far-edge GitOps: doco-cd ${DOCO_CD_VERSION}"
  [ -n "$GITOPS_REPO" ] || die "GITOPS_REPO is empty"
  have docker || die "docker is not installed: run bootstrap.sh first"
  docker compose version >/dev/null 2>&1 || die "gitops needs docker compose"

  local repo="$GITOPS_REPO" first_setup=""
  case "$repo" in
    https://*|git@*) ;;
    */*) repo="https://github.com/${repo%.git}.git" ;;
    *) die "GITOPS_REPO must be owner/repo or a clone URL" ;;
  esac
  [ -f "$GITOPS_DIR/compose.yaml" ] || first_setup=1
  mkdir -p "$GITOPS_DIR/docker-config"
  chmod 700 "$GITOPS_DIR" "$GITOPS_DIR/docker-config"

  # 1. what to watch
  {
    echo "- url: ${repo}"
    echo "  reference: ${GITOPS_BRANCH}"
    echo "  interval: ${GITOPS_INTERVAL}"
    if [ -n "$GITOPS_PATH" ]; then
      echo "  deployments:"
      echo "    - name: $(basename "$GITOPS_PATH" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9_\n-' '-')"
      echo "      working_dir: ${GITOPS_PATH}"
    fi
  } > "$GITOPS_DIR/poll-config.yaml"
  ok "watching ${repo}${GITOPS_PATH:+ /$GITOPS_PATH} (${GITOPS_BRANCH}, every ${GITOPS_INTERVAL}s)"

  # 2. git token: GITOPS_TOKEN, else the saved one, else ask if the repo is private
  local env_file="$GITOPS_DIR/.env" token="${GITOPS_TOKEN:-}"
  if [ -z "$token" ] && [ -f "$env_file" ]; then
    token="$(sed -n 's/^GIT_ACCESS_TOKEN=//p' "$env_file")"
  fi
  if [ -z "$token" ] && [[ "$repo" == https://github.com/* ]] \
     && [ "$(curl -s -o /dev/null -w '%{http_code}' "${repo%.git}")" != "200" ]; then
    echo "    ${repo} is private. Create a fine-grained token: github.com/settings/personal-access-tokens"
    echo "    (Only select repositories -> this repo; Permissions -> Contents: Read-only)"
    token="$(ask_secret "Paste GitHub token: ")"
    [ -n "$token" ] || die "private repo needs a token: re-run in a terminal or set GITOPS_TOKEN"
  fi
  ( umask 077
    { echo "DOCO_CD_VERSION=${DOCO_CD_VERSION}"
      echo "TZ=$(cat /etc/timezone 2>/dev/null || echo UTC)"
      echo "GIT_ACCESS_TOKEN=${token}"
    } > "$env_file" )
  [ -n "$token" ] && ok "git token saved in $env_file (mode 600)"

  # 3. private ghcr.io images: GHCR_TOKEN, else ask once on first setup
  local dcfg="$GITOPS_DIR/docker-config/config.json" ghcr="${GHCR_TOKEN:-}"
  if [ -z "$ghcr" ] && [ -n "$first_setup" ] && has_tty && ! grep -qs '"ghcr.io"' "$dcfg"; then
    echo "    Private images on ghcr.io need a classic token with read:packages:"
    echo "    github.com/settings/tokens/new?scopes=read:packages  (Enter to skip if images are public)"
    ghcr="$(ask_secret "Paste ghcr.io token (or Enter): ")"
  fi
  if [ -n "$ghcr" ]; then
    local ghcr_user="${GHCR_USER:-$(printf '%s' "$repo" | sed -E 's#https://github.com/([^/]+)/.*#\1#')}"
    ( umask 077
      printf '{"auths":{"ghcr.io":{"auth":"%s"}}}\n' "$(printf '%s:%s' "$ghcr_user" "$ghcr" | base64 | tr -d '\n')" > "$dcfg" )
    ok "ghcr.io login saved for ${ghcr_user}"
  fi
  [ -f "$dcfg" ] || ( umask 077; echo '{}' > "$dcfg" )

  # 4. doco-cd itself
  cat > "$GITOPS_DIR/compose.yaml" <<'YAML'
# Generated by local-bootstrap (gitops step). Re-run the step to change settings.
services:
  doco-cd:
    container_name: doco-cd
    image: ghcr.io/kimdre/doco-cd:${DOCO_CD_VERSION}
    restart: unless-stopped
    environment:
      TZ: ${TZ:-UTC}
      LOG_LEVEL: info
      GIT_ACCESS_TOKEN: ${GIT_ACCESS_TOKEN:-}
      GIT_AUTH_DOMAINS: "- domains: [github.com]"
      POLL_CONFIG_FILE: /poll-config.yaml
      DOCKER_CONFIG: /docker-config
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock
      - ./poll-config.yaml:/poll-config.yaml:ro
      - ./docker-config:/docker-config:ro
      - data:/data
    cap_drop: [ALL]
    healthcheck:
      start_period: 15s
      interval: 30s
      timeout: 5s
      retries: 3
volumes:
  data:
YAML

  (cd "$GITOPS_DIR" && dk compose up -d --remove-orphans --quiet-pull)
  ok "doco-cd running; logs: cd $GITOPS_DIR && docker compose logs -f"
}

main() {
  [ "$(id -u)" -ne 0 ] || die "run as your normal user, not root (sudo is used where needed)"
  step_gitops
}

# Called on the last line so a truncated `curl | bash` download runs nothing.
main "$@"
