#!/usr/bin/env bash

if [[ -f ".env" ]]; then
    source .env
fi

if [[ -z "$RECIPIENT" ]]; then
    echo "Error: no se definió RECIPIENT. Configúralo en .env o exporta la variable."
    exit 1
fi  

#Obtiene el parametro que se necesita para que el sript funcione
if [[ -z "$1" ]]; then
    echo "Uso: $0 <nombre_del_servicio>"
    exit 2
fi

SERVICE="$1"

timestamp() {
    date +"%Y-%m-%d %H:%M:%S"
}

status=$(systemctl is-active --quiet "$SERVICE"; echo $?)

if systemctl is-active --quiet "$SERVICE"; then
    state="active"
else
    state=$(systemctl is-active "$SERVICE" 2>/dev/null || echo "unknown")
fi

log_entry="$(timestamp) | servicio: $SERVICE | estado: $state"
echo "$log_entry" >> "$LOGFILE"

echo "$log_entry"

if [[ "$state" != "active" ]]; then
    echo "ALERTA: el servicio '$SERVICE' NO está activo (estado: $state)."

    if command -v mail >/dev/null 2>&1; then
        echo -e "Alerta: el servicio $SERVICE en $(hostname) no está activo.\nEstado: $state\nHora: $(timestamp)" \
        | mail -s "ALERTA servicio: $SERVICE - $(hostname)" "$RECIPIENT"
        echo "$(timestamp) | notificación enviada via mail a $RECIPIENT" >> "$LOGFILE"
    elif command -v sendmail >/dev/null 2>&1; then
    {
        echo "Subject: ALERTA servicio: $SERVICE - $(hostname)"
        echo "To: $RECIPIENT"
        echo "Content-Type: text/plain; charset=\"utf-8\""
        echo
        echo "Alerta: el servicio $SERVICE en $(hostname) no está activo."
        echo "Estado: $state"
        echo "Hora: $(timestamp)"
    } | sendmail -t
    echo "$(timestamp) | notificación enviada via sendmail a $RECIPIENT" >> "$LOGFILE"
    else
        echo "$(timestamp) | No se encontró 'mail' ni 'sendmail' para enviar notificación." >> "$LOGFILE"
        echo "No se pudo enviar correo: instala mailutils o configura sendmail/ssmtp/postfix."
    fi
else
    echo "$(timestamp) | servicio $SERVICE está activo" >> "$LOGFILE"
fi

exit 0
