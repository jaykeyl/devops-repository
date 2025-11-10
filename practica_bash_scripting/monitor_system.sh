#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="$SCRIPT_DIR/.env"
if [[ -f "$ENV_FILE" ]]; then
    source "$ENV_FILE"
fi

: "${LOG_DIR:=/var/log/monitoring}"
: "${ALERT_FILE:=$LOG_DIR/alerts.log}"
: "${CPU_THRESHOLD:=80}"
: "${RAM_THRESHOLD:=80}"
: "${DISK_THRESHOLD:=80}"
: "${RECIPIENT:=}"
: "${WEBHOOK_URL:=}"
: "${WEBHOOK_TYPE:=slack}"
: "${METRICS_KEEP_DAYS:=30}"

mkdir -p "$LOG_DIR"
touch "$ALERT_FILE"

if [[ -t 1 ]]; then
    RED=$'\e[31m'
    GREEN=$'\e[32m'
    YELLOW=$'\e[33m'
    BLUE=$'\e[34m'
    BOLD=$'\e[1m'
    RESET=$'\e[0m'
else
    RED=""; GREEN=""; YELLOW=""; BLUE=""; BOLD=""; RESET=""
fi

timestamp() { date +"%Y-%m-%d %H:%M:%S"; }
today_date() { date +"%Y%m%d"; }

get_cpu_usage() {
    if top -bn1 >/dev/null 2>&1; then
        local line
        line=$(top -bn1 | grep -i "cpu(s)" | head -n1 || true)
        if [[ -n "$line" ]]; then
        local idle
        idle=$(echo "$line" | awk -F',' '{ for(i=1;i<=NF;i++){ if($i ~ /id/){ print $i } } }' | sed 's/[^0-9.,]//g' | tr ',' '.')
        if [[ -n "$idle" ]]; then
            awk -v id="$idle" 'BEGIN { printf "%.1f", 100 - id }'
            return
        fi
        fi
    fi

    if command -v mpstat >/dev/null 2>&1; then
        local idle
        idle=$(mpstat 1 1 | awk '/all/ {print $(NF)}' | tr ',' '.')
        if [[ -n "$idle" ]]; then
        awk -v id="$idle" 'BEGIN { printf "%.1f", 100 - id }'
        return
        fi
    fi

    if [[ -r /proc/stat ]]; then
        read -r cpu user nice system idle iowait irq softirq steal guest guest_nice < <(awk '/^cpu /{print}' /proc/stat)
        local total1=$((user + nice + system + idle + iowait + irq + softirq + steal))
        sleep 1
        read -r cpu2 user2 nice2 system2 idle2 iowait2 irq2 softirq2 steal2 guest2 guest_nice2 < <(awk '/^cpu /{print}' /proc/stat)
        local total2=$((user2 + nice2 + system2 + idle2 + iowait2 + irq2 + softirq2 + steal2))
        local diff_total=$((total2 - total1))
        local diff_idle=$((idle2 - idle))
        if [[ $diff_total -gt 0 ]]; then
        awk -v dt="$diff_total" -v di="$diff_idle" 'BEGIN { printf "%.1f", (100 * (dt - di) / dt) }'
        return
        fi
    fi

    echo "0.0"
}

get_ram_usage() {
    if command -v free >/dev/null 2>&1; then
        read -r total used free shared buffcache available < <(free -m | awk '/^Mem:/ {print $2, $3, $4, $5, $6, $7}')
        if [[ -n "$total" && "$total" -gt 0 ]]; then
        awk -v t="$total" -v a="$available" 'BEGIN { printf "%.1f", ( (t - a) / t ) * 100 }'
        return
        fi
    fi
    echo "0.0"
}

get_disk_usage() {
    if command -v df >/dev/null 2>&1; then
        df -P -T 2>/dev/null | awk 'NR>1 && $2 !~ /tmpfs|devtmpfs|squashfs|overlay/ { gsub("%","",$6); print $6 }' | sort -n | tail -n1 || echo "0"
    else
        echo "0"
    fi
}

notify_alert() {
    local subject="$1"
    local body="$2"

    if [[ -n "$RECIPIENT" && "$(command -v mail || true)" != "" ]]; then
        echo -e "$body" | mail -s "$subject" "$RECIPIENT" && echo "$(timestamp) | Enviado mail a $RECIPIENT" >> "$ALERT_FILE" || true
    fi

    if [[ -n "$WEBHOOK_URL" ]]; then
        if command -v jq >/dev/null 2>&1; then
        if [[ "$WEBHOOK_TYPE" == "discord" ]]; then
            payload=$(jq -n --arg c "$body" '{content: $c}')
        else
            payload=$(jq -n --arg c "$body" '{text: $c}')
        fi
        else
        if [[ "$WEBHOOK_TYPE" == "discord" ]]; then
            payload="{\"content\":\"$(echo "$body" | sed ':a;N;$!ba;s/"/\\"/g; s/\n/\\n/g')\"}"
        else
            payload="{\"text\":\"$(echo "$body" | sed ':a;N;$!ba;s/"/\\"/g; s/\n/\\n/g')\"}"
        fi
        fi

        curl -s -X POST -H "Content-Type: application/json" -d "$payload" "$WEBHOOK_URL" >/dev/null 2>&1 || true
        echo "$(timestamp) | Webhook notificación enviada (si WEBHOOK_URL está configurado)" >> "$ALERT_FILE"
    fi
}

CPU_USED=$(get_cpu_usage)
RAM_USED=$(get_ram_usage)
DISK_MAX_USED=$(get_disk_usage)

CPU_USED_NUM=$(echo "$CPU_USED" | sed 's/,/./g')
RAM_USED_NUM=$(echo "$RAM_USED" | sed 's/,/./g')
DISK_USED_NUM=$(echo "$DISK_MAX_USED" | sed 's/,/./g')

METRICS_FILE="$LOG_DIR/metrics_$(today_date).log"
METRICS_LINE="$(timestamp) | CPU=${CPU_USED_NUM}% RAM=${RAM_USED_NUM}% DISK=${DISK_USED_NUM}%"
echo "$METRICS_LINE" >> "$METRICS_FILE"

ALERTS=()

# usar awk para comparar decimales
if awk -v v="$CPU_USED_NUM" -v t="$CPU_THRESHOLD" 'BEGIN{if(v+0 > t+0) exit 0; exit 1}'; then
    ALERTS+=("CPU:${CPU_USED_NUM}% > ${CPU_THRESHOLD}%")
fi
if awk -v v="$RAM_USED_NUM" -v t="$RAM_THRESHOLD" 'BEGIN{if(v+0 > t+0) exit 0; exit 1}'; then
    ALERTS+=("RAM:${RAM_USED_NUM}% > ${RAM_THRESHOLD}%")
fi
if awk -v v="$DISK_USED_NUM" -v t="$DISK_THRESHOLD" 'BEGIN{if(v+0 > t+0) exit 0; exit 1}'; then
    ALERTS+=("DISK:${DISK_USED_NUM}% > ${DISK_THRESHOLD}%")
fi

if [[ ${#ALERTS[@]} -gt 0 ]]; then
    ALERT_MSG="ALERTA: Se superaron umbrales en $(hostname) - $(timestamp)
Detalles:
    ${ALERTS[*]}
Métricas:
    CPU=${CPU_USED_NUM}% (umbral ${CPU_THRESHOLD}%)
    RAM=${RAM_USED_NUM}% (umbral ${RAM_THRESHOLD}%)
    DISK=${DISK_USED_NUM}% (umbral ${DISK_THRESHOLD}%)
Métrica línea: $METRICS_LINE
"
    echo "$ALERT_MSG" >> "$ALERT_FILE"
    echo -e "${BOLD}${RED}$(timestamp) - ALERTA${RESET}"
    echo -e "${RED}${ALERT_MSG}${RESET}"
    notify_alert "ALERTA: recursos altos en $(hostname)" "$ALERT_MSG"
else
    echo -e "${GREEN}$(timestamp) - OK: CPU=${CPU_USED_NUM}% RAM=${RAM_USED_NUM}% DISK=${DISK_USED_NUM}%${RESET}"
fi

if command -v find >/dev/null 2>&1 && [[ "$METRICS_KEEP_DAYS" -gt 0 ]]; then
    find "$LOG_DIR" -type f -name "metrics_*.log" -mtime +"$METRICS_KEEP_DAYS" -exec rm -f {} \; || true
fi

exit 0
