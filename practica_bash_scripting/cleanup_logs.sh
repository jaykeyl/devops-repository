#!/usr/bin/env bash
set -euo pipefail

ENV_FILE="$(dirname "$0")/.env"
if [[ -f "$ENV_FILE" ]]; then
    source "$ENV_FILE"
fi

# Valores por defecto si no están en .env
: "${BACKUP_DIR:=/backup/logs}"
: "${LOG_DIR:=/var/log}"
: "${DAYS:=7}"
: "${LOGFILE:=/var/log/cleanup_logs_activity.log}"
: "${RECIPIENT:=}"

timestamp() { date +"%Y-%m-%d %H:%M:%S"; }

log() {
    echo "$(timestamp) | $*" | tee -a "$LOGFILE"
}

cleanup_tmp() {
    [[ -n "${TMP_LIST:-}" && -f "$TMP_LIST" ]] && rm -f "$TMP_LIST"
}
trap cleanup_tmp EXIT

if [[ "$EUID" -ne 0 ]]; then
    log "AVISO: se recomienda ejecutar este script con privilegios (root). Se continuará, pero puede fallar al acceder a /var/log o mover archivos."
fi

mkdir -p "$BACKUP_DIR"
chmod 750 "$BACKUP_DIR" || true

TMP_LIST="$(mktemp)"
if [[ "$LOGFILE" == "$LOG_DIR"* ]]; then
    EXCLUDE_PARAM="-not -path $LOGFILE"
else
    EXCLUDE_PARAM=""
fi

log "Buscando archivos en '$LOG_DIR' con más de $DAYS días..."
find "$LOG_DIR" -type f -mtime +"$DAYS" $EXCLUDE_PARAM -print > "$TMP_LIST" || true

if [[ ! -s "$TMP_LIST" ]]; then
    log "No se encontraron archivos con más de $DAYS días. Nada que hacer."
    exit 0
fi

COUNT=$(wc -l < "$TMP_LIST" | tr -d ' ')
log "Se encontraron $COUNT archivos. Preparando compresión..."

TIMESTAMP=$(date +"%Y%m%d-%H%M%S")
ARCHIVE="$BACKUP_DIR/logs-backup-$TIMESTAMP.tar.gz"

tar -czf "$ARCHIVE" -T "$TMP_LIST" --warning=no-file-changed
if [[ $? -ne 0 ]]; then
    log "ERROR: la creación del archivo $ARCHIVE falló."
    exit 2
fi

log "Archivo creado: $ARCHIVE"

if tar -tzf "$ARCHIVE" > /dev/null 2>&1; then
    log "Verificación del archivo $ARCHIVE: OK"
else
    log "ERROR: la verificación del archivo $ARCHIVE falló. NO se eliminarán archivos originales."
    exit 3
fi

log "Eliminando archivos originales listados..."
SUCCESS_COUNT=0
FAIL_COUNT=0
while IFS= read -r file; do
    if [[ -f "$file" ]]; then
        if rm -f -- "$file"; then
        log "ELIMINADO: $file"
        SUCCESS_COUNT=$((SUCCESS_COUNT+1))
    else
        log "FALLO AL ELIMINAR: $file"
        FAIL_COUNT=$((FAIL_COUNT+1))
    fi
    else
        log "NO ENCONTRADO (ya eliminado?): $file"
    fi
done < "$TMP_LIST"

log "Resumen: eliminados=$SUCCESS_COUNT fallidos=$FAIL_COUNT"

if [[ -n "${RECIPIENT}" ]]; then
    SUBJECT="Backup logs: $COUNT archivos -> $(basename "$ARCHIVE")"
    BODY="Backup creado: $ARCHIVE
Archivos procesados: $COUNT
Eliminados: $SUCCESS_COUNT
Fallidos: $FAIL_COUNT
Host: $(hostname)
Fecha: $(timestamp)
"
    if command -v mail >/dev/null 2>&1; then
        echo -e "$BODY" | mail -s "$SUBJECT" "$RECIPIENT" && log "Notificación enviada a $RECIPIENT via mail."
    elif command -v sendmail >/dev/null 2>&1; then
    {
        echo "Subject: $SUBJECT"
        echo "To: $RECIPIENT"
        echo
        echo "$BODY"
    } | sendmail -t && log "Notificación enviada a $RECIPIENT via sendmail."
    else
        log "No se encontró 'mail' ni 'sendmail'. No se pudo enviar notificación a $RECIPIENT."
    fi
fi

log "Script finalizado correctamente."
exit 0
