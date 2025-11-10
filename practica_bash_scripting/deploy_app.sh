#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="$SCRIPT_DIR/.env"
if [[ -f "$ENV_FILE" ]]; then
    source "$ENV_FILE"
fi

: "${REPO_URL:=https://github.com/rayner-villalba-coderoad-com/clash-of-clan.git}"
: "${DEPLOY_DIR:=/var/www/clash-of-clan}"
: "${BRANCH:=main}"
: "${RESTART_CMD:=systemctl restart nginx}"
: "${DEPLOY_LOG:=./deploy.log}"
: "${WEBHOOK_URL:=}"
: "${WEBHOOK_TYPE:=slack}"

timestamp() { date +"%Y-%m-%d %H:%M:%S"; }

log() {
    echo "$(timestamp) | $*" | tee -a "$DEPLOY_LOG"
}

notify() {
    local status="$1" 
    local message="$2"
    if [[ -z "$WEBHOOK_URL" ]]; then
        return 0
    fi
    
    if [[ "$WEBHOOK_TYPE" == "discord" ]]; then
        payload=$(jq -n --arg m "$message" '{content: $m}')
    else
        payload=$(jq -n --arg m "$message" '{text: $m}')
    fi
    
    curl -s -X POST -H "Content-Type: application/json" -d "$payload" "$WEBHOOK_URL" >/dev/null 2>&1 || \
    log "ADVERTENCIA: fallo al enviar notificación al webhook."
}

abort_deploy() {
    local msg="$1"
    log "ERROR: $msg"
    notify "failure" "🚨 DEPLOY FALLIDO: $msg - Host: $(hostname) - $(timestamp)"
    exit 1
}

log "Iniciando despliegue: repo=$REPO_URL branch=$BRANCH dest=$DEPLOY_DIR"

mkdir -p "$(dirname "$DEPLOY_DIR")"

if [[ ! -d "$DEPLOY_DIR/.git" ]]; then
    log "No se encontró repositorio en $DEPLOY_DIR. Clonando..."
    if git clone --branch "$BRANCH" "$REPO_URL" "$DEPLOY_DIR" >>"$DEPLOY_LOG" 2>&1; then
        log "Clonado correctamente."
    else
        abort_deploy "git clone falló. Revisa REPO_URL y permisos."
    fi
else
    log "Repositorio existente. Haciendo git fetch y reset en $DEPLOY_DIR..."
    pushd "$DEPLOY_DIR" >/dev/null || abort_deploy "No se puede entrar a $DEPLOY_DIR"
    if git fetch origin "$BRANCH" >>"$DEPLOY_LOG" 2>&1; then
        log "fetch OK"
    else
        popd >/dev/null
        abort_deploy "git fetch falló."
    fi
    
    if git rev-parse --verify "$BRANCH" >/dev/null 2>&1; then
        git checkout "$BRANCH" >>"$DEPLOY_LOG" 2>&1 || { popd >/dev/null; abort_deploy "git checkout $BRANCH falló."; }
    else
        git checkout -b "$BRANCH" "origin/$BRANCH" >>"$DEPLOY_LOG" 2>&1 || { popd >/dev/null; abort_deploy "Creación de rama local $BRANCH falló."; }
    fi
    
    if git reset --hard "origin/$BRANCH" >>"$DEPLOY_LOG" 2>&1; then
        log "reset al origin/$BRANCH OK"
    else
        popd >/dev/null
        abort_deploy "git reset falló."
    fi
    popd >/dev/null
fi

log "Reiniciando servicio con: $RESTART_CMD"
if $RESTART_CMD >>"$DEPLOY_LOG" 2>&1; then
    log "Servicio reiniciado correctamente."
else
    abort_deploy "Fallo al ejecutar: $RESTART_CMD"
fi

pushd "$DEPLOY_DIR" >/dev/null || abort_deploy "No se puede acceder a $DEPLOY_DIR para obtener commit."
CURRENT_COMMIT=$(git rev-parse --short HEAD 2>/dev/null || echo "unknown")
popd >/dev/null

SUMMARY="DEPLOY OK: repo=$(basename "$REPO_URL") branch=$BRANCH commit=$CURRENT_COMMIT host=$(hostname) time=$(timestamp)"
log "$SUMMARY"
notify "success" "$SUMMARY"

exit 0
