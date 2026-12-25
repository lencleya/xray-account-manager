#!/bin/bash

VERSION="0.59"
CONFIG_DIR="/usr/local/etc/xray"
CONFIG="/usr/local/etc/xray/config.json"
KEY_FILE="/usr/local/etc/xray/reality.key"
STATE_FILE="/usr/local/etc/xray/manager-state.json"
SERVER_LINKS_FILE="/usr/local/etc/xray/server-links.json"
XRAY_BIN="/usr/local/bin/xray"
SERVICE="xray"
CLIENT_DIR="/usr/local/etc/xray/clients"

TELEGRAM_CONFIG="/usr/local/etc/xray/telegram.conf"
TELEGRAM_PROXY_PORT=40809

PORT=443

SNI_LIST=(
        "dl.google.com"		
		"api.avito.ru"
		"apple.com"
		"www.cloudflare.com"		
		"eh.vk.com"
		"github.com"
		"m.vk.ru"
		"www.microsoft.com"
		"ozon.ru"
		"wb.ru"
		"www.twitch.tv"
		"www.vk.com"
		"ya.ru"
		"sun6-21.userapi.com"
		"cloudcdn-m9-12.cdn.yandex.net"		
)

FINGERPRINT_LIST=(
		"firefox"
		"safari"
		"edge"
		"chrome"
)

GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# =========================
# Utils
# =========================


error_exit() {
    echo -e "${RED}✗ $1${NC}"
	pause
	exit 1
}

error_message() {
    echo -e "${RED}✗ $1${NC}"
	pause    
}

pause() {
    echo ""
    read -r -p "Нажмите Enter для продолжения..." _
}
success_message() {
    echo -e "${GREEN}✓ $1${NC}"	
	echo "";	
}

clear_if_interactive() {
    if [ -t 1 ]; then
        clear
    fi
}

print_manager_header() {
    local role="not-initialized"
    local server_name="-"

    if [ -f "$STATE_FILE" ] && command -v jq >/dev/null 2>&1; then
        role=$(jq -r '.role // empty' "$STATE_FILE" 2>/dev/null)
        server_name=$(jq -r '.server_name // empty' "$STATE_FILE" 2>/dev/null)
        role="${role:-unknown}"
        server_name="${server_name:--}"
    fi

    echo -e "${YELLOW}========== ${role} [${server_name}] v${VERSION} ==========${NC}"
}

require_cmd() {
    local cmd="$1"
    if command -v "$cmd" >/dev/null 2>&1; then
        return 0
    fi
    if [ -x "$cmd" ]; then
        return 0
    fi
    error_exit "Команда '$cmd' не найдена"
}

get_server_ip() {
    local ip
    ip=$(curl -4 -s --max-time 5 ifconfig.me 2>/dev/null || true)

    if [[ ! "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
        ip=$(ip -4 -o addr show scope global 2>/dev/null |
            awk '{split($4, a, "/"); print a[1]; exit}')
    fi

    if [[ ! "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
        ip=$(hostname -I 2>/dev/null | tr ' ' '\n' |
            awk '/^([0-9]{1,3}\.){3}[0-9]{1,3}$/ {print; exit}')
    fi

    if [[ ! "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
        error_exit "Не удалось определить IPv4-адрес сервера"
    fi
    echo "$ip"
}

format_bytes() {
    local bytes="$1"
    local unit="B"
    local value="$bytes"
    if [ -z "$bytes" ]; then
        echo "0 B"
        return
    fi
    if [ "$bytes" -ge 1099511627776 ] 2>/dev/null; then
        value=$((bytes / 1099511627776))
        unit="TB"
    elif [ "$bytes" -ge 1073741824 ] 2>/dev/null; then
        value=$((bytes / 1073741824))
        unit="GB"
    elif [ "$bytes" -ge 1048576 ] 2>/dev/null; then
        value=$((bytes / 1048576))
        unit="MB"
    elif [ "$bytes" -ge 1024 ] 2>/dev/null; then
        value=$((bytes / 1024))
        unit="KB"
    fi
    echo "${value} ${unit}"
}
user_online() {
    local NAME="$1"
    local ips=$(awk -v since="$(date -d '15 minutes ago' '+%Y/%m/%d %H:%M:%S')" '$1 " " $2 >= since && $0 ~ /'"$NAME"'/ && /accepted/ {match($0, /from ([0-9.]+):/, a); print a[1]}' /var/log/xray/access.log | sort | uniq)

    if [ -n "$ips" ]; then
        local count=$(echo "$ips" | wc -l)
        if [ "$count" -eq 1 ]; then
            echo -e "${GREEN}✅ $ips${NC}"  # один IP
        else
            local ip_list=$(echo "$ips" | tr '\n' ',' | sed 's/,$//' | sed 's/,/, /g')
            echo -e "${GREEN}✅ $ip_list${NC}"
        fi
    fi
}


restart_xray() {
    systemctl restart "$SERVICE" || error_exit "Не удалось перезапустить xray"

    if ! systemctl is-active --quiet "$SERVICE"; then
        echo "Логи:"
        journalctl -u "$SERVICE" -n 20 --no-pager
        error_exit "Xray не запустился"
    fi

    echo -e "${GREEN}✓ Xray работает${NC}"
}

confirm_apply_config() {
    if ! test_xray_config; then
        echo -e "${RED}✗ Конфигурация не применена: сначала исправьте ошибки Xray${NC}"
        return 1
    fi

    if [ "${XRAY_MANAGER_AUTO_APPLY:-0}" = "1" ]; then
        restart_xray
        return
    fi

    if [ ! -t 0 ]; then
        echo -e "${YELLOW}Конфигурация сохранена, но не применена к Xray.${NC}"
        echo "Для применения выполните: $0 restart"
        return 0
    fi

    read -r -p "Применить конфигурацию и перезапустить Xray? [Y/n]: " answer
    case "$answer" in
        ""|[Yy]|[Yy][Ee][Ss]) restart_xray ;;
        [Nn]|[Nn][Oo])
            echo -e "${YELLOW}Конфигурация сохранена без перезапуска Xray.${NC}"
            echo "Для применения выполните: $0 restart"
            ;;
        *)
            echo -e "${YELLOW}Неизвестный ответ. Конфигурация сохранена без перезапуска Xray.${NC}"
            echo "Для применения выполните: $0 restart"
            ;;
    esac
}

check_keys() {
    if [ ! -f "$KEY_FILE" ]; then
        error_exit "Файл ключей не найден. Запустите init"		
    fi

    source "$KEY_FILE"

    if [ -z "${PRIVATE_KEY:-}" ] || [ -z "${PUBLIC_KEY:-}" ]; then
        error_exit "Некорректный файл ключей"
    fi
}

check_config() {
    if [ ! -f "$CONFIG" ]; then
        error_exit "Конфиг не найден. Запустите init"		
    fi

    require_cmd jq

    local pk
    pk=$(jq -r '.inbounds[0].streamSettings.realitySettings.privateKey // empty' "$CONFIG" 2>/dev/null)
    if [ -z "$pk" ]; then
        error_exit "В конфиге не найден privateKey"
    fi
}

ensure_telegram_proxy_inbound() {
    check_config

    if jq -e --arg tag "telegram-socks" \
        '.inbounds[]? | select(.tag == $tag)' "$CONFIG" >/dev/null 2>&1; then
        return 0
    fi

    local tmp
    tmp=$(mktemp "${CONFIG}.tmp.XXXXXX") || error_exit "Не удалось создать временный конфиг для Telegram-прокси"
    if ! jq --arg tag "telegram-socks" --argjson port "$TELEGRAM_PROXY_PORT" \
        '.inbounds += [{
            listen: "127.0.0.1",
            port: $port,
            protocol: "socks",
            settings: {auth: "noauth", udp: false},
            tag: $tag
        }]' "$CONFIG" > "$tmp"; then
        rm -f "$tmp"
        error_exit "Не удалось добавить локальный SOCKS-прокси для Telegram"
    fi

    chmod 644 "$tmp"
    mv -f "$tmp" "$CONFIG" || {
        rm -f "$tmp"
        error_exit "Не удалось сохранить конфиг с локальным SOCKS-прокси"
    }

    echo -e "${YELLOW}Локальный SOCKS-прокси для Telegram добавлен: 127.0.0.1:${TELEGRAM_PROXY_PORT}${NC}"
    echo "Для применения конфигурации выполните: $0 restart"
    return 10
}

is_empty_xray_config() {
    [ -f "$CONFIG" ] || return 1
    require_cmd jq
    jq -e 'type == "object" and (keys | length == 0)' "$CONFIG" >/dev/null 2>&1
}

validate_server_role() {
    case "${1:-}" in
        standalone|entry|exit) return 0 ;;
        *) return 1 ;;
    esac
}

select_server_role() {
    local role="${1:-}"

    if [ -n "$role" ]; then
        validate_server_role "$role" || error_exit "Неизвестная роль сервера: $role. Допустимы standalone, entry, exit"
        echo "$role"
        return 0
    fi

    echo "Выберите роль сервера:" >&2
    echo "1) standalone — самостоятельный сервер" >&2
    echo "2) entry      — входной сервер" >&2
    echo "3) exit       — выходной сервер" >&2
    read -r -p "Роль [1]: " role
    role="${role:-1}"

    case "$role" in
        1) echo "standalone" ;;
        2) echo "entry" ;;
        3) echo "exit" ;;
        standalone|entry|exit) echo "$role" ;;
        *) error_exit "Неверная роль сервера: $role" ;;
    esac
}

save_manager_state() {
    local role="$1"
    local server_name="$2"
    local tmp

    validate_server_role "$role" || error_exit "Неверная роль сервера: $role"
    [ -n "$server_name" ] || error_exit "Имя сервера не может быть пустым"

    mkdir -p "$CONFIG_DIR"
    tmp=$(mktemp "${STATE_FILE}.tmp.XXXXXX") || error_exit "Не удалось создать временный файл состояния"
    if ! jq -n --arg role "$role" --arg server_name "$server_name" \
        '{schema_version: 1, role: $role, server_name: $server_name}' > "$tmp"; then
        rm -f "$tmp"
        error_exit "Не удалось сформировать состояние менеджера"
    fi
    chmod 600 "$tmp"
    mv -f "$tmp" "$STATE_FILE" || {
        rm -f "$tmp"
        error_exit "Не удалось сохранить состояние менеджера"
    }
}

load_manager_state() {
    local role

    [ -f "$STATE_FILE" ] || return 1
    require_cmd jq

    if ! jq -e '
        .schema_version == 1 and
        (.role | type == "string" and ( . == "standalone" or . == "entry" or . == "exit" )) and
        (.server_name | type == "string" and length > 0)
    ' "$STATE_FILE" >/dev/null 2>&1; then
        echo -e "${RED}✗ Некорректное состояние менеджера: $STATE_FILE${NC}" >&2
        return 1
    fi

    role=$(jq -r '.role' "$STATE_FILE")
    echo "$role"
}

require_manager_role() {
    local role

    role=$(load_manager_state) || {
        echo -e "${RED}✗ Роль сервера не настроена. Выполните: $0 init${NC}" >&2
        return 1
    }
    echo "$role"
}

require_client_role() {
    local role

    role=$(require_manager_role) || return 1
    case "$role" in
        standalone|entry) echo "$role" ;;
        exit)
            echo -e "${RED}✗ На сервере с ролью exit клиентские аккаунты недоступны${NC}" >&2
            return 1
            ;;
    esac
}

initialize_server_links() {
    local tmp

    [ -f "$SERVER_LINKS_FILE" ] && return 0
    tmp=$(mktemp "${SERVER_LINKS_FILE}.tmp.XXXXXX") || error_exit "Не удалось создать файл связей серверов"
    if ! jq -n '{schema_version: 1, links: []}' > "$tmp"; then
        rm -f "$tmp"
        error_exit "Не удалось сформировать файл связей серверов"
    fi
    chmod 600 "$tmp"
    mv -f "$tmp" "$SERVER_LINKS_FILE" || {
        rm -f "$tmp"
        error_exit "Не удалось сохранить файл связей серверов"
    }
}

validate_server_links_file() {
    local file="$1"

    jq -e '
        def outgoing($doc; $node):
            [$doc.links[] | select(.source_server == $node) | .target_server];
        def reaches($doc; $node; $target; $seen):
            if $node == $target then true
            elif ($seen | index($node)) != null then false
            else any(outgoing($doc; $node)[]; reaches($doc; .; $target; ($seen + [$node])))
            end;

        . as $root |
        ($root.schema_version == 1) and
        ($root.links | type == "array") and
        (all($root.links[];
            (.type == "entry-to-exit") and
            (.source_server | type == "string" and length > 0) and
            (.target_server | type == "string" and length > 0) and
            (.source_server != .target_server) and
            (.remote_port | type == "number" and . > 0 and . < 65536) and
            (.remote_uuid | type == "string" and length > 0)
        )) and
        ([$root.links[] | .source_server] | unique) as $sources |
        all($sources[];
            . as $source |
            all(outgoing($root; $source)[]; (reaches($root; .; $source; [$source]) | not))
        )
    ' "$file" >/dev/null 2>&1
}

save_server_link() {
    local link_type="$1"
    local source_server="$2"
    local target_server="$3"
    local remote_address="$4"
    local remote_port="$5"
    local remote_uuid="$6"
    local remote_public_key="$7"
    local remote_short_id="$8"
    local remote_server_name="$9"
    local remote_fingerprint="${10}"
    local tmp

    initialize_server_links
    tmp=$(mktemp "${SERVER_LINKS_FILE}.tmp.XXXXXX") || error_exit "Не удалось создать временный файл связи"
    if ! jq \
        --arg link_type "$link_type" \
        --arg source_server "$source_server" \
        --arg target_server "$target_server" \
        --arg remote_address "$remote_address" \
        --argjson remote_port "$remote_port" \
        --arg remote_uuid "$remote_uuid" \
        --arg remote_public_key "$remote_public_key" \
        --arg remote_short_id "$remote_short_id" \
        --arg remote_server_name "$remote_server_name" \
        --arg remote_fingerprint "$remote_fingerprint" \
        '.links = [ {
            type: $link_type,
            source_server: $source_server,
            target_server: $target_server,
            remote_address: $remote_address,
            remote_port: $remote_port,
            remote_uuid: $remote_uuid,
            remote_public_key: $remote_public_key,
            remote_short_id: $remote_short_id,
            remote_server_name: $remote_server_name,
            remote_fingerprint: $remote_fingerprint
        } ]' "$SERVER_LINKS_FILE" > "$tmp"; then
        rm -f "$tmp"
        error_exit "Не удалось сформировать связь между серверами"
    fi
    if ! validate_server_links_file "$tmp"; then
        rm -f "$tmp"
        error_exit "Связь между серверами не прошла валидацию или образует цикл"
    fi
    chmod 600 "$tmp"
    mv -f "$tmp" "$SERVER_LINKS_FILE" || {
        rm -f "$tmp"
        error_exit "Не удалось сохранить связь между серверами"
    }
}

configure_entry_role() {
    local remote_address remote_port remote_uuid remote_public_key
    local remote_short_id remote_server_name remote_fingerprint
    local local_server_name remote_node_name="$2"
    local tmp

    echo "Настройка связи Entry → Exit:"
    local_server_name="$1"
    read -r -p "Имя Exit: " remote_node_name
    read -r -p "Адрес Exit: " remote_address
    read -r -p "Порт Exit [443]: " remote_port
    remote_port="${remote_port:-443}"
    read -r -p "UUID служебной связи (тот же, что показал Exit): " remote_uuid
    read -r -p "PublicKey Exit: " remote_public_key
    read -r -p "ShortId Exit: " remote_short_id
    read -r -p "SNI Exit [dl.google.com]: " remote_server_name
    remote_server_name="${remote_server_name:-dl.google.com}"
    read -r -p "Fingerprint Exit [chrome]: " remote_fingerprint
    remote_fingerprint="${remote_fingerprint:-chrome}"

    [ -n "$remote_address" ] || error_exit "Адрес Exit не может быть пустым"
    [ -n "$remote_uuid" ] || error_exit "UUID служебной связи не может быть пустым"
    [ -n "$remote_public_key" ] || error_exit "PublicKey Exit не может быть пустым"
    [ -n "$remote_short_id" ] || error_exit "ShortId Exit не может быть пустым"
    [ -n "$remote_node_name" ] || error_exit "Имя Exit не может быть пустым"
    [[ "$remote_port" =~ ^[0-9]+$ ]] || error_exit "Порт Exit должен быть числом"

    tmp=$(mktemp "${CONFIG}.tmp.XXXXXX") || error_exit "Не удалось создать временный конфиг Entry"
    if ! jq \
        --arg address "$remote_address" \
        --argjson port "$remote_port" \
        --arg id "$remote_uuid" \
        --arg public_key "$remote_public_key" \
        --arg short_id "$remote_short_id" \
        --arg server_name "$remote_server_name" \
        --arg fingerprint "$remote_fingerprint" \
        '.inbounds[0].streamSettings.network = "raw" |
         .outbounds += [{
            tag: "to-foreign",
            protocol: "vless",
            settings: { address: $address, port: $port, id: $id, encryption: "none", flow: "xtls-rprx-vision" },
            streamSettings: {
                network: "raw",
                security: "reality",
                realitySettings: {
                    fingerprint: $fingerprint,
                    serverName: $server_name,
                    publicKey: $public_key,
                    shortId: $short_id,
                    spiderX: "/"
                }
            }
         }] |
         .routing.rules += [{type: "field", network: "tcp,udp", outboundTag: "to-foreign"}]' "$CONFIG" > "$tmp"; then
        rm -f "$tmp"
        error_exit "Не удалось сформировать конфигурацию Entry"
    fi
    mv -f "$tmp" "$CONFIG" || {
        rm -f "$tmp"
        error_exit "Не удалось сохранить конфигурацию Entry"
    }
    save_server_link "entry-to-exit" "$local_server_name" "$remote_node_name" \
        "$remote_address" "$remote_port" "$remote_uuid" "$remote_public_key" \
        "$remote_short_id" "$remote_server_name" "$remote_fingerprint"
}

configure_exit_role() {
    local peer_uuid
    local local_server_name="$1"
    local remote_node_name
    local tmp

    echo "Настройка входящей связи Entry → Exit:"
    read -r -p "Имя Entry: " remote_node_name
    read -r -p "UUID служебной связи Entry [Enter — сгенерировать]: " peer_uuid
    if [ -z "$peer_uuid" ]; then
        peer_uuid=$($XRAY_BIN uuid) || error_exit "Не удалось сгенерировать UUID служебной связи"
        echo "Сгенерированный UUID служебной связи: $peer_uuid"
        echo "Сохраните его и укажите тот же UUID при инициализации Entry."
    fi
    [ -n "$remote_node_name" ] || error_exit "Имя Entry не может быть пустым"

    tmp=$(mktemp "${CONFIG}.tmp.XXXXXX") || error_exit "Не удалось создать временный конфиг Exit"
    if ! jq --arg id "$peer_uuid" \
        '.inbounds[0].streamSettings.network = "raw" |
         .inbounds[0].settings.clients += [{id: $id, flow: "xtls-rprx-vision", email: "__server_link__entry"}]' \
        "$CONFIG" > "$tmp"; then
        rm -f "$tmp"
        error_exit "Не удалось сформировать конфигурацию Exit"
    fi
    mv -f "$tmp" "$CONFIG" || {
        rm -f "$tmp"
        error_exit "Не удалось сохранить конфигурацию Exit"
    }
    initialize_server_links
    save_server_link "entry-to-exit" "$remote_node_name" "$local_server_name" \
        "" 443 "$peer_uuid" "" "" "" ""
}

configure_role() {
    case "$1" in
        standalone) ;;
        entry) configure_entry_role "$2" ;;
        exit) configure_exit_role "$2" ;;
        *) error_exit "Неизвестная роль сервера: $1" ;;
    esac
}

# =========================
# Init / Keys
# =========================

gen_keys_and_config() {
    require_cmd "$XRAY_BIN"

    local requested_role="${1:-}"
    local role
    local server_name
	
	

	if [ -f "$KEY_FILE" ] || [ -f "$STATE_FILE" ] || \
        { [ -f "$CONFIG" ] && ! is_empty_xray_config; }; then
        echo -e "${RED}xray уже инициализирован, файл конфигурации и файл ключей расположен ${CONFIG_DIR}${NC}"
        echo -e "${YELLOW}Для повторной инициализации требуется явное удаление состояния и конфигурации:${NC}"
        echo "$CONFIG"
        echo "$KEY_FILE"
        echo "$STATE_FILE"
        return 1
    fi

    role=$(select_server_role "$requested_role") || return 1
    read -r -p "Имя сервера [$(hostname)]: " server_name
    server_name="${server_name:-$(hostname)}"

	if ! validate_server_role "$role"; then
	    error_exit "Неверная роль сервера: $role"
	fi

    #mkdir -p "$CLIENT_DIR" "$CONFIG_DIR"
	
	clear_if_interactive
	
	print_manager_header
	echo ""
    echo -e "${YELLOW}🔐 Генерация Reality ключей...${NC}"
     
   
    local output
    output=$($XRAY_BIN x25519)

    PRIVATE_KEY=$(echo "$output" | awk -F': ' '/Private/{print $2; exit}')
    PUBLIC_KEY=$(echo "$output" | awk -F': ' '/Public/{print $2; exit}')
	
    if [ -z "$PRIVATE_KEY" ] || [ -z "$PUBLIC_KEY" ]; then
        error_exit "Не удалось сгенерировать ключи"
    fi
	
	echo ""
	echo "Выберите SNI для Reality:"
	COLUMNS=1
	PS3="Выберите домен: "
	select SNI in "${SNI_LIST[@]}"; do
		if [[ -n "$SNI" ]]; then
			echo "Выбрано: $SNI"
			break
		else
			echo "Неверный выбор, попробуйте снова"
		fi
	done
	
	clear
	
	echo ""
	echo "Выберите Fingerprint для Reality:"
	COLUMNS=1
	PS3="Выберите браузер: "
	select FINGERPRINT in "${FINGERPRINT_LIST[@]}"; do
		if [[ -n "$FINGERPRINT" ]]; then
			echo "Выбрано: $FINGERPRINT"
			break
		else
			echo "Неверный выбор, попробуйте снова"
		fi
	done
	
    SHORT_ID=$(openssl rand -hex 4)

    cat > "$KEY_FILE" <<EOF
PRIVATE_KEY=$PRIVATE_KEY
PUBLIC_KEY=$PUBLIC_KEY
SNI=$SNI
FINGERPRINT=$FINGERPRINT
SHORT_ID=$SHORT_ID
EOF

     touch "$KEY_FILE"
 
    chmod 644 "$KEY_FILE"
    echo -e "${GREEN}✓ Ключи сохранены: $KEY_FILE${NC}"

    echo -e "${YELLOW}📄 Генерация дефолтного конфига: $CONFIG${NC}"

    cat > "$CONFIG" <<EOF
{
  "dns": {
    "servers": ["1.1.1.1", "8.8.8.8", "8.8.4.4"]
  },
  "api": {
    "tag": "api",
    "services": ["StatsService"]
  },
  "policy": {
    "levels": {
      "0": {
        "statsUserUplink": true,
        "statsUserDownlink": true
      }
    },
    "system": {
      "statsInboundUplink": true,
      "statsInboundDownlink": true
    }
  },
  "stats": {},
  "inbounds": [
    {
      "listen": "0.0.0.0",
      "port": ${PORT},
      "protocol": "vless",
      "settings": {
        "clients": [],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "show": true,
          "dest": "${SNI}:${PORT}",
          "xver": 0,
          "serverNames": ["${SNI}"],
          "privateKey": "${PRIVATE_KEY}",
          "shortIds": ["${SHORT_ID}"]
        }
      },
      "tag": "vless-in"
    },
    {
      "listen": "127.0.0.1",
      "port": 10085,
      "protocol": "dokodemo-door",
      "settings": { "address": "127.0.0.1" },
      "tag": "api"
    },
    {
      "listen": "127.0.0.1",
      "port": ${TELEGRAM_PROXY_PORT},
      "protocol": "socks",
      "settings": { "auth": "noauth", "udp": false },
      "tag": "telegram-socks"
    }
  ],
  "outbounds": [
    { "protocol": "freedom", "settings": {}, "tag": "direct" },
    { "protocol": "freedom", "tag": "api" }
  ],
  "routing": {
    "rules": [
      {
        "type": "field",
        "inboundTag": ["api"],
        "outboundTag": "api"
      }
    ]
  },
  "log": {
    "access": "/var/log/xray/access.log",
    "error": "/var/log/xray/error.log",
    "loglevel": "warning",
    "dnsLog": false,
    "maskAddress": ""
  }
}
EOF

    configure_role "$role" "$server_name"
    save_manager_state "$role" "$server_name"
    initialize_server_links
    
	chmod 644 "$CONFIG"
    echo -e "${GREEN}✓ Конфиг сохранён: $CONFIG${NC}"
    confirm_apply_config
}
 
# =========================
# Clients
# =========================

client_exists_by_name() {
    local name="$1"
    jq -e --arg name "$name" '.inbounds[0].settings.clients[]? | select((.email // "") | startswith("__server_link__") | not) | select(.email == $name)' "$CONFIG" >/dev/null 2>&1
}

get_name_by_uuid() {
    local uuid="$1"
    jq -r --arg id "$uuid" '.inbounds[0].settings.clients[]? | select((.email // "") | startswith("__server_link__") | not) | select(.id==$id) | .email' "$CONFIG"
}

get_uuid_by_name() {
    local name="$1"
    jq -r --arg name "$name" '.inbounds[0].settings.clients[]? | select((.email // "") | startswith("__server_link__") | not) | select(.email==$name) | .id' "$CONFIG"
}

list_clients() {
    jq -r '.inbounds[0].settings.clients[]? | select((.email // "") | startswith("__server_link__") | not) | "\(.email)\t\(.id)"' "$CONFIG"
}

list_clients_table() {
    check_config
    require_cmd jq
	
	
	clear_if_interactive
	
	print_manager_header
	echo ""
    echo "Список пользователей"
    echo ""    


    local clients
    clients=$(list_clients)

    if [ -z "$clients" ]; then
        echo -e "${YELLOW}Список пользователей пуст${NC}"
        return 0
    fi

    local index=0
    local max_name=4
    local max_uuid=4
    local names=()
    local uuids=()

    while IFS=$'\t' read -r name uuid; do
        [ -z "$name" ] && continue
        index=$((index + 1))
        names+=("$name")
        uuids+=("$uuid")

        local name_len=${#name}
        local uuid_len=${#uuid}
        if [ "$name_len" -gt "$max_name" ]; then
            max_name=$name_len
        fi
        if [ "$uuid_len" -gt "$max_uuid" ]; then
            max_uuid=$uuid_len
        fi
    done <<< "$clients"

    printf "%-4s  %-*s  %-*s\n" "ID" "$max_name" "Name" "$max_uuid" "UUID"
    printf "%-4s  %-*s  %-*s\n" "----" "$max_name" "----" "$max_uuid" "----"
    local i
    for ((i=0; i<index; i++)); do
        local num=$((i + 1))
        printf "%-4s  %-*s  %-*s\n" "${num}." "$max_name" "${names[$i]}" "$max_uuid" "${uuids[$i]}"
    done
}
select_user_menu() {
    check_config
    require_cmd jq

    local show_uuid="${1:-yes}"
    local clients
    clients=$(list_clients)

    if [ -z "$clients" ]; then
        echo -e "${YELLOW}Список пользователей пуст${NC}" >&2
        return 1
    fi

    local index=0
    local names=()
    local uuids=()
    local max_name=4
    local max_uuid=4

    while IFS=$'\t' read -r name uuid; do
        name=$(echo "$name" | xargs)
        uuid=$(echo "$uuid" | xargs)
        [ -z "$name" ] && continue
        index=$((index + 1))
        names+=("$name")
        uuids+=("$uuid")
        local name_len=${#name}
        local uuid_len=${#uuid}
        if [ "$name_len" -gt "$max_name" ]; then
            max_name=$name_len
        fi
        if [ "$uuid_len" -gt "$max_uuid" ]; then
            max_uuid=$uuid_len
        fi
    done <<< "$clients"

    if [ "$show_uuid" = "yes" ]; then
        printf "%-4s  %-*s  %-*s\n" "ID" "$max_name" "Name" "$max_uuid" "UUID" >&2
        printf "%-4s  %-*s  %-*s\n" "----" "$max_name" "----" "$max_uuid" "----" >&2
        local i
        for ((i=0; i<index; i++)); do
            local num=$((i + 1))
            printf "%-4s  %-*s  %-*s\n" "${num}." "$max_name" "${names[$i]}" "$max_uuid" "${uuids[$i]}" >&2
        done
    else
        printf "%-4s  %-*s\n" "ID" "$max_name" "Name" >&2
        printf "%-4s  %-*s\n" "----" "$max_name" "----" >&2
        local i
        for ((i=0; i<index; i++)); do
            local num=$((i + 1))
            printf "%-4s  %-*s\n" "${num}." "$max_name" "${names[$i]}" >&2
        done
    fi

    echo "" >&2
    echo -n "Введите номер (B - назад): " >&2
    read -r choice

    case "$choice" in
        [Bb]) return 2 ;;
        *)
            if [[ "$choice" =~ ^[0-9]+$ ]] && [ "$choice" -ge 1 ] && [ "$choice" -le "$index" ]; then
                local idx=$((choice - 1))
                echo "${names[$idx]}|${uuids[$idx]}"
                return 0
            fi
            echo -e "${RED}Неверный выбор${NC}" >&2
            return 1
            ;;
    esac
}

add_client() {
    check_keys
    check_config
    require_cmd jq
	
	clear_if_interactive
	
	print_manager_header
	echo ""
    echo "Создание нового пользователя:"
    echo ""    

    local name="$1"
    if [ -z "$name" ]; then
        read -r -p "Введите имя пользователя: " name
    fi

    if [ -z "$name" ]; then
        error_exit "Имя не может быть пустым"
    fi

    if client_exists_by_name "$name"; then
        error_exit "Пользователь '$name' уже существует"
    fi

    local uuid
    uuid=$($XRAY_BIN uuid)

    local tmp
    tmp=$(mktemp)

    #jq --arg id "$uuid" --arg name "$name" '.inbounds[0].settings.clients += [{"id": $id, "flow": "", "email": $name}]' "$CONFIG" > "$tmp" && mv "$tmp" "$CONFIG"
    jq --arg id "$uuid" --arg name "$name" '.inbounds[0].settings.clients += [{"id": $id, "email": $name, "flow": "xtls-rprx-vision"}]' "$CONFIG" > "$tmp" && mv "$tmp" "$CONFIG"

    chmod 644 "$CONFIG"

    echo -e "${GREEN}✓ Пользователь добавлен${NC}"
    echo "Имя: $name"
    echo "UUID: $uuid"
    echo ""

    generate_client_config "$uuid" "$name"
    confirm_apply_config

    echo ""
    generate_link "$uuid" "$name"

   
	# Загружаем Telegram настройки если файл существует
	if [ -f "$TELEGRAM_CONFIG" ]; then
		source "$TELEGRAM_CONFIG"
	fi
	
	if [[ -n "${TELEGRAM_TOKEN:-}" && -n "${TELEGRAM_CHAT:-}" ]]; then
		echo ""
		echo "Отправка файла конфигурации в Telegram бота..."
		send_config_to_telegram "$name"

	else
		echo ""
		success_message "Конфиг с настроенными маршрутами и правилами сохранён в: $CLIENT_DIR/${name}.json"
		echo "Скопируйте содержимое и вставьте в VPN клиент HAPP или аналогичные."
		echo ""
		echo "Чтобы включить отправку в Telegram, настройте бота через меню (пункт 9)"
		echo ""
	fi
}

remove_client_by_uuid() {
    check_config
    require_cmd jq
	
	clear_if_interactive
	
	print_manager_header
	echo ""
    echo "Удаление пользователя:"
    echo ""    


    local selected
    selected=$(select_user_menu "yes") || {
        [ $? -eq 2 ] && return 0
        return 1
    }

    local email
    local uuid
    email=$(echo "$selected" | awk -F'|' '{print $1}')
    uuid=$(echo "$selected" | awk -F'|' '{print $2}')

    if [ -z "$email" ] || [ -z "$uuid" ]; then
        echo -e "${YELLOW}⚠ Пользователь не найден${NC}"
        return 1
    fi

    local tmp
    tmp=$(mktemp)

    jq --arg id "$uuid" \
       '.inbounds[0].settings.clients |= map(select(.id != $id))' \
       "$CONFIG" > "$tmp" && mv "$tmp" "$CONFIG"

    if [ -d "$CLIENT_DIR" ]; then
        local file="$CLIENT_DIR/${email}.json"
        [ -f "$file" ] && rm -f "$file"
    fi

    chmod 644 "$CONFIG"
    confirm_apply_config

    echo -e "${GREEN}✓ Пользователь удалён: $email${NC}"
}

# =========================
# Link / QR / Config
# =========================

generate_qr() {
    local link="$1"
    if ! command -v qrencode >/dev/null 2>&1; then
        echo -e "${YELLOW}⚠ qrencode не установлен${NC}"
        return
    fi

    echo ""
    qrencode -t ANSIUTF8 "$link"
    echo ""
}

generate_link() {
    check_keys
	
    local uuid="$1"
    local name="$2"

    local server_ip
    server_ip=$(get_server_ip)

    local link
    link="vless://${uuid}@${server_ip}:${PORT}?type=tcp&security=reality&pbk=${PUBLIC_KEY}&fp=${FINGERPRINT}&sni=${SNI}&sid=${SHORT_ID}#${name}"
	
    generate_qr "$link"

    echo "Ссылка для подключения без правил роутинга (все подключения идут через vpn):"
    echo "$link"
}

qr_link_menu() {
    check_keys
    check_config
	
	
	clear_if_interactive
	
	print_manager_header
	echo ""
    echo "Сгенерировать QR-код и ссылку для подключения:"
    echo ""    


    local selected
    selected=$(select_user_menu "no") || {
        [ $? -eq 2 ] && return 0
        return 1
    }

    local name
    local uuid
    name=$(echo "$selected" | awk -F'|' '{print $1}')
    uuid=$(echo "$selected" | awk -F'|' '{print $2}')

    if [ -z "$name" ] || [ -z "$uuid" ]; then
        echo -e "${YELLOW}⚠ Пользователь не найден${NC}"
        return 1
    fi

    generate_link "$uuid" "$name"
}

show_user_config() {
    local name="$1"

    if [ -z "$name" ]; then
        read -r -p "Введите имя пользователя: " name
    fi

    if [ -z "$name" ]; then
        echo -e "${YELLOW}⚠ Имя не введено${NC}"
        return 1
    fi

    local file="$CLIENT_DIR/${name}.json"
    if [ ! -f "$file" ]; then
        echo -e "${YELLOW}⚠ Конфиг пользователя не найден: $file${NC}"
        return 1
    fi

    clear_if_interactive
    cat "$file"
}

send_config_to_telegram() {
    local name="$1"
	
	
	#clear_if_interactive
	
	print_manager_header
	echo ""
    echo "Отправка конфига в телеграм-бота:"
    echo ""    


    if [ -z "$name" ]; then
        local selected
        selected=$(select_user_menu "no") || {
            [ $? -eq 2 ] && return 0
            return 1
        }

        name=$(echo "$selected" | awk -F'|' '{print $1}')
    fi

    if [ -z "$name" ]; then
        echo -e "${YELLOW}⚠ Пользователь не найден${NC}"
        return 1
    fi

    local file="$CLIENT_DIR/${name}.json"
    if [ ! -f "$file" ]; then
        echo -e "${YELLOW}⚠ Конфиг не найден: $file${NC}"
        return 1
    fi

    ensure_telegram_proxy_inbound
    local proxy_status=$?
    if [ "$proxy_status" -eq 10 ]; then
        echo -e "${YELLOW}⚠ Локальный Telegram-прокси добавлен, но Xray ещё не перезапущен.${NC}"
        echo "Выполните: $0 restart, затем повторите отправку."
        return 1
    elif [ "$proxy_status" -ne 0 ]; then
        return 1
    fi

    send_telegram_file "$file" "xray-config-${name}.json" && \
        echo -e "${GREEN}✓ Конфиг отправлен в Telegram${NC}" || {
        echo -e "${YELLOW}⚠ Не удалось отправить конфиг${NC}"
        return 1
    }
}

# =========================
# Client Config Generator
# =========================

generate_client_config() {
    check_keys

    local uuid="$1"
    local name="$2"
    local mode="${3:-masked}"
    local tmp

    case "$mode" in
        masked|plain) ;;
        *) error_exit "Режим профиля должен быть masked или plain" ;;
    esac

    local server_ip
    server_ip=$(get_server_ip)

    local file="$CLIENT_DIR/${name}.json"

    cat > "$file" <<EOF
{
  "log": { "loglevel": "warning" },
  "dns": {
    "queryStrategy": "PreferIPv4",
    "servers": ["1.1.1.1", "8.8.8.8"]
  },
  "inbounds": [
    {
      "protocol": "socks",
      "listen": "127.0.0.1",
      "port": 10808,
      "settings": {
        "auth": "noauth",
        "udp": true,
        "userLevel": 8
      },
      "sniffing": {
        "enabled": true,
		"routeOnly": true,
        "destOverride": ["http", "tls"]
      }
    }
  ],
  "outbounds": [
    {
      "protocol": "vless",
      "settings": {
        "address": "${server_ip}",
        "port": ${PORT},
        "id": "${uuid}",
        "encryption": "none",
        "flow": "xtls-rprx-vision"
      },
      "streamSettings": {
        "finalmask": {
          "tcp": [
            {
              "type": "fragment",
              "settings": {
                "packets": "tlshello",
                "length": "10-20",
                "delay": "0"
              }
            }
          ]
        },
        "network": "raw",
        "security": "reality",
        "realitySettings": {
          "serverName": "${SNI}",
          "publicKey": "${PUBLIC_KEY}",
          "shortId": "${SHORT_ID}",
          "fingerprint": "${FINGERPRINT}",
          "spiderX": "/"
        }
      },
      "tag": "proxy"
    },
    { "protocol": "freedom", "tag": "direct" },
    { "protocol": "blackhole", "tag": "block" }
  ],
  "remarks": "${name}",
  "routing": {
    "domainStrategy": "IPIfNonMatch",
    "rules": [
      {
        "type": "field",
        "domain": [
						"domain:2ip.io",
						"domain:speedtest.net",
						"domain:cloudflare.com",
						"domain:fastly.net",
						"domain:fastly.com",

						"domain:cdninstagram.com",
						"domain:chatgpt.com",
						"domain:fbcdn.net",
						"domain:ggpht.com",
						"domain:googlevideo.com",
						"domain:gvt1.com",
						"domain:ig.me",
						"domain:instagram.com",
						"domain:openai.com",

						"domain:remotedesktop.google.com",
						"domain:googleapis.com",
						"domain:gstatic.com",
						"domain:chromoting.com",

						"domain:tiktok.com",
						"domain:tiktokcdn.com",
						"domain:tiktokv.com",
						"domain:tiktokcdn-us.com",
						"domain:byteoversea.com",
						"domain:tiktokcdn-in.com",
						"domain:tlivecdn.com",
						"domain:ttlivecdn.com",
						"domain:muscdn.com",
						"domain:tik-tokapi.com",
						"domain:ttoversea.net",
						"domain:ttoverseaus.net",
						"domain:ibytedtos.com",
						"domain:ipstatp.com",
						"domain:musical.ly",
						"domain:tiktokcdn-eu.com",
						"domain:tiktokd.net",
						"domain:tiktokd.org",
						"domain:tiktokv.us",
						"domain:tiktokw.us",
						"domain:ttwstatic.com",
						"domain:tiktokv.eu",
						"domain:soundcloud.com",
						"domain:soundcloud.cloud",
						"domain:wide-youtube.l.google.com",
						"domain:youtu.be",
						"domain:youtube-nocookie.com",
						"domain:youtube-ui.l.google.com",
						"domain:youtube.com",
						"domain:yt-video-upload.l.google.com",
						"domain:yt.be",
						"domain:ytimg.com",

						"domain:t.me",
						"domain:tg.dev",
						"domain:tg.org",
						"domain:tx.me",
						"domain:teleg.xyz",
						"domain:telegram.ai",
						"domain:telegram.asia",
						"domain:telegram.biz",
						"domain:telegram.cloud",
						"domain:telegram.cn",
						"domain:telegram.co",
						"domain:telegram.com",
						"domain:telegram.de",
						"domain:telegram.dev",
						"domain:telegram.dog",
						"domain:telegram.eu",
						"domain:telegram.fr",
						"domain:telegram.host",
						"domain:telegram.in",
						"domain:telegram.info",
						"domain:telegram.io",
						"domain:telegram.jp",
						"domain:telegram.me",
						"domain:telegram.net",
						"domain:telegram.org",
						"domain:telegram.qa",
						"domain:telegram.ru",
						"domain:telegram.services",
						"domain:telegram.solutions",
						"domain:telegram.space",
						"domain:telegram.team",
						"domain:telegram.tech",
						"domain:telegram.uk",
						"domain:telegram.us",
						"domain:telegram.website",
						"domain:telegram.xyz",
						"domain:telegramapp.org",
						"domain:telegra.ph",
						"domain:telesco.pe",
						"domain:nicegram.app",
						"domain:telegramdownload.com",
						"domain:cdn-telegram.org",
						"domain:comments.app",
						"domain:contest.com",
						"domain:fragment.com",
						"domain:graph.org",
						"domain:quiz.directory",
						"domain:tdesktop.com",
						"domain:telega.one",
						"domain:telegram-cdn.org",
						"domain:usercontent.dev",
						"domain:tgram.org",
						"domain:torg.org", 

						"domain:wa.me",
						"domain:wl.co",
						"domain:whatsappbrand.com",
						"domain:whatsapp.net",
						"domain:whatsapp.com",					
						"domain:whatsapp.cc",
						"domain:whatsapp.org",
						"domain:whatsapp-plus.info",
						"domain:whatsapp-plus.me",
						"domain:whatsapp.tv",
						"domain:whatsapp-plus.net",
						"domain:whatsapp.info",                    

						"domain:imo.im", 
						"domain:imoim.net",
						"domain:kzhi.tech",

						"domain:aistudio.google.com",
						"domain:gemini.google.com",
                        "domain:opencode.ai",
                        "domain:openrouter.ai"
                    
        ],
        "outboundTag": "proxy"
      },
	  {
				"type": "field",
				"ip": [
						"91.108.4.0/22",
						"91.108.8.0/22",
						"91.108.12.0/22",
						"91.108.16.0/22",
						"91.108.20.0/22",
						"91.108.56.0/22",
						"149.154.160.0/20",

						"192.12.31.0/24", 

						"34.128.0.0/10",
						"64.233.160.0/19",
						"74.125.0.0/16",
						"108.170.192.0/18",
						"108.177.0.0/17",
						"142.250.0.0/15",
						"142.251.0.0/16",
						"172.217.0.0/19",
						"172.217.32.0/20",
						"172.217.48.0/21",
						"172.217.64.0/18",
						"172.217.128.0/17",
						"192.178.0.0/15",
						"209.85.128.0/17",
						"216.58.192.0/19",
						"216.239.32.0/20",
						"216.239.48.0/21",
						"216.239.56.0/22",
						"216.239.61.0/24",
						"216.239.62.0/23",

						"31.13.24.0/17",
						"45.64.40.0/22",
						"57.141.0.0/20",
						"57.144.0.0/14",
						"66.220.144.0/20",
						"69.63.176.0/20",
						"69.171.224.0/19",
						"74.119.76.0/22",
						"102.132.96.0/20",
						"103.4.96.0/22",
						"129.134.0.0/17",
						"157.240.0.0/17",
						"157.240.192.0/18",
						"163.70.128.0/17",
						"173.252.64.0/19",
						"173.252.96.0/19",
						"179.60.192.0/22",
						"185.60.216.0/22",
						"204.15.20.0/22",

						"13.249.8.0/24",
						"54.194.106.0/24",
						
						"173.245.48.0/20",
						"103.21.244.0/22",
						"103.22.200.0/22",
						"103.31.4.0/22",
						"141.101.64.0/18",
						"108.162.192.0/18",
						"190.93.240.0/20",
						"188.114.96.0/20",
						"197.234.240.0/22",
						"198.41.128.0/17",
						"162.158.0.0/15",
						"104.16.0.0/13",
						"104.24.0.0/14",
						"172.64.0.0/13",
						"131.0.72.0/22", 
						"2400:cb00::/32",
						"2606:4700::/32",
						"2803:f800::/32",
						"2405:b500::/32",
						"2405:8100::/32",
						"2a06:98c0::/29",
						"2c0f:f248::/32",
						
						
						"23.235.32.0/20",
						"43.249.72.0/22",
						"103.244.50.0/24",
						"103.245.222.0/23",
						"103.245.224.0/24",
						"104.156.80.0/20",
						"140.248.64.0/18",
						"140.248.128.0/17",
						"146.75.0.0/16",
						"151.101.0.0/16",
						"157.52.64.0/18",
						"167.82.0.0/17",
						"167.82.128.0/20",
						"167.82.160.0/20",
						"167.82.224.0/20",
						"172.111.64.0/18",
						"185.31.16.0/22",
						"199.27.72.0/21",
						"199.232.0.0/16",
						"2a04:4e40::/32" 
				],
				"outboundTag": "proxy"
	  },
      {
        "type": "field",
        "network": "tcp,udp",
        "outboundTag": "direct"
      }
    ]
  }
}
EOF

    if [ "$mode" = "plain" ]; then
        require_cmd jq
        tmp=$(mktemp "${file}.tmp.XXXXXX") || error_exit "Не удалось создать временный профиль"
        if ! jq 'del(.outbounds[] | select(.tag == "proxy").streamSettings.finalmask)' "$file" > "$tmp"; then
            rm -f "$tmp"
            error_exit "Не удалось отключить finalmask в профиле"
        fi
        mv -f "$tmp" "$file" || {
            rm -f "$tmp"
            error_exit "Не удалось сохранить профиль без finalmask"
        }
    fi

    echo -e "${GREEN}✓ Конфиг клиента сохранён: $file${NC}"
}

regenerate_client_config() {
    local name="${1:-}"
    local uuid
    local mode="${2:-}"

    check_config
    check_keys
    require_cmd jq

    if [ -z "$name" ]; then
        read -r -p "Введите имя пользователя: " name
    fi
    [ -n "$name" ] || error_exit "Имя пользователя не может быть пустым"

    if [ -z "$mode" ]; then
        read -r -p "Режим профиля [masked/plain, по умолчанию masked]: " mode
        mode="${mode:-masked}"
    fi

    uuid=$(get_uuid_by_name "$name")
    [ -n "$uuid" ] && [ "$uuid" != "null" ] || error_exit "Пользователь '$name' не найден"

    generate_client_config "$uuid" "$name" "$mode"
    echo -e "${GREEN}✓ Профиль пользователя обновлён в режиме $mode${NC}"
}

show_entry_connection_settings() {
    local role
    local server_name
    local service_uuid
    local server_port

    role=$(require_manager_role) || return 1
    if [ "$role" != "exit" ]; then
        echo -e "${RED}✗ Этот пункт доступен только на сервере с ролью exit${NC}" >&2
        return 1
    fi

    check_keys
    require_cmd jq

    server_name=$(jq -r '.server_name' "$STATE_FILE")
    service_uuid=$(jq -r --arg target "$server_name" \
        '.links[]? | select(.type == "entry-to-exit" and .target_server == $target) | .remote_uuid' \
        "$SERVER_LINKS_FILE" | head -n 1)
    if [ -z "$service_uuid" ] || [ "$service_uuid" = "null" ]; then
        echo -e "${RED}✗ UUID связи Entry → Exit не найден${NC}" >&2
        return 1
    fi

    server_port=$(jq -r '.inbounds[0].port // 443' "$CONFIG" 2>/dev/null)

    echo "Настройки для подключения Entry сервера"
    echo ""
    echo "IP:                  $(get_server_ip)"
    echo "Port:                $server_port"
    echo "UUID служебной связи: $service_uuid"
    echo "PublicKey Exit:      $PUBLIC_KEY"
    echo "ShortId Exit:        $SHORT_ID"
    echo "SNI Exit:            $SNI"
    echo "Fingerprint Exit:    $FINGERPRINT"
    echo ""
    echo "SNI должен совпадать с serverNames на Exit."
    echo "Fingerprint используется на Entry; значение chrome можно оставить."
}

mask_link_value() {
    local value="$1"
    local length=${#value}

    if [ -z "$value" ] || [ "$value" = "null" ]; then
        echo "-"
    elif [ "$length" -le 8 ]; then
        echo "****"
    else
        echo "${value:0:4}...${value: -4}"
    fi
}

show_server_link_status() {
    local role
    local server_name
    local link
    local remote_address
    local remote_port
    local remote_uuid
    local remote_server_name
    local remote_fingerprint
    local remote_public_key
    local remote_short_id

    role=$(require_manager_role) || return 1
    check_config
    require_cmd jq

    server_name=$(jq -r '.server_name' "$STATE_FILE")
    echo "Роль: $role"
    echo "Имя сервера: $server_name"

    if [ "$role" = "standalone" ]; then
        echo "Связь Entry → Exit: не настроена"
        echo "Исходящий трафик: direct"
        return 0
    fi

    if [ ! -f "$SERVER_LINKS_FILE" ]; then
        echo -e "${RED}✗ Файл связей не найден: $SERVER_LINKS_FILE${NC}"
        return 1
    fi
    if ! validate_server_links_file "$SERVER_LINKS_FILE"; then
        echo -e "${RED}✗ Файл связей повреждён или не прошёл проверку${NC}"
        return 1
    fi

    if [ "$role" = "entry" ]; then
        link=$(jq -c --arg name "$server_name" \
            '.links[]? | select(.type == "entry-to-exit" and .source_server == $name)' \
            "$SERVER_LINKS_FILE" | head -n 1)
    else
        link=$(jq -c --arg name "$server_name" \
            '.links[]? | select(.type == "entry-to-exit" and .target_server == $name)' \
            "$SERVER_LINKS_FILE" | head -n 1)
    fi

    if [ -z "$link" ]; then
        echo -e "${RED}✗ Связь Entry → Exit для этого сервера не найдена${NC}"
        return 1
    fi

    remote_address=$(jq -r '.remote_address // "-"' <<< "$link")
    remote_port=$(jq -r '.remote_port // "-"' <<< "$link")
    remote_uuid=$(jq -r '.remote_uuid // "-"' <<< "$link")
    remote_server_name=$(jq -r '.remote_server_name // "-"' <<< "$link")
    remote_fingerprint=$(jq -r '.remote_fingerprint // "-"' <<< "$link")
    remote_public_key=$(jq -r '.remote_public_key // "-"' <<< "$link")
    remote_short_id=$(jq -r '.remote_short_id // "-"' <<< "$link")

    echo "Тип связи: entry-to-exit"
    echo "Удалённый сервер: $remote_address:$remote_port"
    echo "UUID связи: $(mask_link_value "$remote_uuid")"
    echo "PublicKey: $(mask_link_value "$remote_public_key")"
    echo "ShortId: $(mask_link_value "$remote_short_id")"
    echo "SNI: $remote_server_name"
    echo "Fingerprint: $remote_fingerprint"

    if [ "$role" = "entry" ]; then
        if jq -e '.outbounds[]? | select(.tag == "to-foreign" and .protocol == "vless")' \
            "$CONFIG" >/dev/null 2>&1; then
            echo -e "${GREEN}✓ outbound to-foreign найден${NC}"
        else
            echo -e "${RED}✗ outbound to-foreign не найден${NC}"
            return 1
        fi

        if jq -e '.routing.rules[]? | select(.outboundTag == "to-foreign")' \
            "$CONFIG" >/dev/null 2>&1; then
            echo -e "${GREEN}✓ правило маршрутизации на to-foreign найдено${NC}"
        else
            echo -e "${RED}✗ правило маршрутизации на to-foreign не найдено${NC}"
            return 1
        fi
    else
        if jq -e '.inbounds[0].settings.clients[]? | select(.email == "__server_link__entry")' \
            "$CONFIG" >/dev/null 2>&1; then
            echo -e "${GREEN}✓ служебный пользователь Entry найден${NC}"
        else
            echo -e "${RED}✗ служебный пользователь Entry не найден${NC}"
            return 1
        fi
    fi
}

test_xray_config() {
    check_config

    if ! command -v "$XRAY_BIN" >/dev/null 2>&1 && [ ! -x "$XRAY_BIN" ]; then
        echo -e "${RED}✗ Команда '$XRAY_BIN' не найдена${NC}"
        return 1
    fi

    local output
    if output=$("$XRAY_BIN" run -test -config "$CONFIG" 2>&1); then
        echo -e "${GREEN}✓ Конфигурация Xray корректна${NC}"
        [ -n "$output" ] && echo "$output"
        return 0
    fi

    echo -e "${RED}✗ Проверка конфигурации Xray не пройдена${NC}"
    [ -n "$output" ] && echo "$output"
    return 1
}

check_entry_exit_link() {
    local role
    local proxy_status
    local http_code
    local proxy_url="socks5h://127.0.0.1:${TELEGRAM_PROXY_PORT}"

    role=$(require_manager_role) || return 1
    show_server_link_status || return 1
    test_xray_config || return 1

    if [ "$role" != "entry" ]; then
        echo "Активную сетевую проверку нужно запускать на Entry-сервере."
        return 0
    fi

    ensure_telegram_proxy_inbound
    proxy_status=$?
    if [ "$proxy_status" -eq 10 ]; then
        echo -e "${YELLOW}⚠ Локальный SOCKS-inbound добавлен, но Xray ещё не перезапущен.${NC}"
        echo "Выполните: $0 restart, затем повторите проверку."
        return 1
    elif [ "$proxy_status" -ne 0 ]; then
        return 1
    fi

    if ! systemctl is-active --quiet "$SERVICE"; then
        echo -e "${RED}✗ Сервис Xray не активен${NC}"
        return 1
    fi

    echo "Проверка выхода Entry → Exit → telegram.org..."
    http_code=$(curl --proxy "$proxy_url" --connect-timeout 10 --max-time 20 \
        -sS -o /dev/null -w '%{http_code}' https://telegram.org 2>/dev/null) || http_code="000"

    if [[ "$http_code" =~ ^[1-5][0-9]{2}$ ]]; then
        echo -e "${GREEN}✓ Соединение через Exit работает (HTTP $http_code)${NC}"
        return 0
    fi

    echo -e "${RED}✗ Не удалось пройти через Entry → Exit (HTTP $http_code)${NC}"
    return 1
}

# =========================
# Telegram
# =========================
load_telegram_config() {
    if [ ! -f "$TELEGRAM_CONFIG" ]; then
        echo -e "${YELLOW}⚠ Telegram не настроен (файл не найден)${NC}"
        return 1
    fi

    source "$TELEGRAM_CONFIG"

    TELEGRAM_PROXY="${TELEGRAM_PROXY:-socks5h://127.0.0.1:${TELEGRAM_PROXY_PORT}}"

    if [[ -z "${TELEGRAM_TOKEN:-}" || -z "${TELEGRAM_CHAT:-}" ]]; then
        echo -e "${YELLOW}⚠ TELEGRAM_TOKEN или TELEGRAM_CHAT пустые${NC}"
        return 1
    fi

    return 0
}

send_telegram_message() {
    local text="$1"

    if [ -z "$text" ]; then
        echo -e "${YELLOW}⚠ Пустое сообщение${NC}"
        return 1
    fi

    load_telegram_config || return 1
    require_cmd curl

    local curl_args=(-sS -f)
    [ -n "$TELEGRAM_PROXY" ] && curl_args+=(--proxy "$TELEGRAM_PROXY")

    curl "${curl_args[@]}" -X POST "https://api.telegram.org/bot${TELEGRAM_TOKEN}/sendMessage" \
        -d "chat_id=${TELEGRAM_CHAT}" \
        --data-urlencode "text=${text}" >/dev/null

    return 0
}
send_telegram_file() {
    local file_path="$1"
    local caption="$2"
    
	if [ -z "$file_path" ] || [ ! -f "$file_path" ]; then
        echo -e "${YELLOW}⚠ Файл не найден: $file_path${NC}"
        return 1
    fi

    load_telegram_config || return 1
    require_cmd curl

    local curl_args=(-sS -f)
    [ -n "$TELEGRAM_PROXY" ] && curl_args+=(--proxy "$TELEGRAM_PROXY")
	
    if [ -n "$caption" ]; then
        curl "${curl_args[@]}" -X POST "https://api.telegram.org/bot${TELEGRAM_TOKEN}/sendDocument" \
            -F "chat_id=${TELEGRAM_CHAT}" \
            -F "document=@${file_path}" \
            -F "caption=${caption}" >/dev/null
    else
        curl "${curl_args[@]}" -X POST "https://api.telegram.org/bot${TELEGRAM_TOKEN}/sendDocument" \
            -F "chat_id=${TELEGRAM_CHAT}" \
            -F "document=@${file_path}" >/dev/null
    fi

    return 0
}

# =========================
# Stats
# =========================

get_all_stats() {
    

    $XRAY_BIN api statsquery --server=127.0.0.1:10085 2>/dev/null | \
    jq -r '
        [ .stat[]
          | select(.name|startswith("user>>>"))
          | {user:(.name|split(">>>")[1]), dir:(.name|split(">>>")[3]), value:.value}
        ]
        | group_by(.user)[]
        | (.[0].user) as $u
        | (map(select(.dir=="uplink")|.value)|add // 0) as $up
        | (map(select(.dir=="downlink")|.value)|add // 0) as $down
        | [$u, $up, $down]
        | @tsv
    '
}

stats_menu() {
    check_config

    require_cmd "$XRAY_BIN"

    while true; do
        clear_if_interactive
        echo -e "${YELLOW}========== XRAY STATS ==========${NC}"
        echo "Пользователи:"
        echo ""

        local clients
        clients=$(list_clients)

        if [ -z "$clients" ]; then
            echo -e "${YELLOW}Список пользователей пуст${NC}"
            echo ""
            read -r -p "B - назад: " _
            return
        fi

        declare -A uplink
        declare -A downlink
        while IFS=$'\t' read -r user up down; do
            [ -z "$user" ] && continue
            uplink["$user"]="$up"
            downlink["$user"]="$down"
        done < <(get_all_stats)

        local index=0
        local names=()
        local uuids=()
        local max_name=4

        while IFS=$'\t' read -r name uuid; do
            [ -z "$name" ] && continue
            index=$((index + 1))
            names+=("$name")
            uuids+=("$uuid")

            local up=${uplink[$name]:-0}
            local down=${downlink[$name]:-0}
            local name_len=${#name}
            if [ "$name_len" -gt "$max_name" ]; then
                max_name=$name_len
            fi
        done <<< "$clients"
         
        if [ "$index" -gt 0 ]; then
            printf "%-4s  %-*s  %-12s  %-12s %-12s\n" "" "$max_name" "Name" "Download" "Upload" "Online"
            printf "%-4s  %-*s  %-12s  %-12s %-12s\n" "" "$max_name" "----" "--------" "------" "------"
            local i
            for ((i=0; i<index; i++)); do
                local name="${names[$i]}"
                local up=${uplink[$name]:-0}
                local down=${downlink[$name]:-0}
                local num=$((i + 1))
				local online=$(user_online "$name")
                printf "%-4s  %-*s  %-12s  %-12s %-12s\n" "${num})" "$max_name" "$name" "$(format_bytes "$down")" "$(format_bytes "$up")" "$online"
            done
        fi

        echo ""
        read -r -p "Введите номер (B - назад, R - обновить): " choice

        case "$choice" in
            [Bb]) return ;;
            [Rr]) continue ;;
            *)
                if [[ "$choice" =~ ^[0-9]+$ ]] && [ "$choice" -ge 1 ] && [ "$choice" -le "$index" ]; then
                    local idx=$((choice - 1))
                    local name="${names[$idx]}"
                    local uuid="${uuids[$idx]}"
                    show_user_stats "$name" "$uuid"
                else
                    echo -e "${RED}Неверный выбор${NC}"
                    pause
                fi
                ;;
        esac
    done
}

show_user_stats() {
    local name="$1"
    local uuid="$2"

    while true; do
        clear_if_interactive
        echo -e "${YELLOW}========== STATS: ${name} ==========${NC}"
        echo "UUID: $uuid"
        echo ""

        local line
        line=$($XRAY_BIN api statsquery --server=127.0.0.1:10085 2>/dev/null | \
            jq -r --arg u "$name" '
                [ .stat[]
                  | select(.name|startswith("user>>>"))
                  | {user:(.name|split(">>>")[1]), dir:(.name|split(">>>")[3]), value:.value}
                ]
                | map(select(.user==$u))
                | (map(select(.dir=="uplink")|.value)|add // 0) as $up
                | (map(select(.dir=="downlink")|.value)|add // 0) as $down
                | [$u, $up, $down]
                | @tsv
            ')

        if [ -z "$line" ]; then
            echo -e "${YELLOW}Статистика не найдена (возможно, пользователь ещё не подключался)${NC}"
        else
            local up
            local down
            IFS=$'\t' read -r _ up down <<< "$line"
            echo "Uplink:   $(format_bytes "$up")"
            echo "Downlink: $(format_bytes "$down")"
            echo "Всего:    $(format_bytes $((up + down)))"
        fi

        echo ""
        read -r -p "B - назад, R - обновить: " action
        case "$action" in
            [Bb]) return ;;
            [Rr]) continue ;;
            *)
                echo -e "${RED}Неверный выбор${NC}"
                pause
                ;;
        esac
    done
}
add_telegram_tokens() {
    clear_if_interactive

    print_manager_header
    echo ""
    echo "Настройка Telegram бота:"
    echo ""

    read -r -p "Введите Telegram Bot Token: " token
    read -r -p "Введите ваш Telegram Chat ID: " chat_id

    # Проверка
    if [[ -z "$token" || -z "$chat_id" ]]; then
        error_message "Токен и Chat ID не могут быть пустыми!"
        pause
        return
    fi

    # Создаем файл если нет
    #mkdir -p "$(dirname "$TELEGRAM_CONFIG")"
	touch $TELEGRAM_CONFIG

# Сохраняем
bash -c "cat > $TELEGRAM_CONFIG" <<EOF
TELEGRAM_TOKEN="$token"
TELEGRAM_CHAT="$chat_id"
TELEGRAM_PROXY="socks5h://127.0.0.1:${TELEGRAM_PROXY_PORT}"
EOF

    chmod 644 "$TELEGRAM_CONFIG"

    ensure_telegram_proxy_inbound || {
        [ "$?" -eq 10 ] && confirm_apply_config
    }

    success_message "Данные Telegram успешно сохранены в $TELEGRAM_CONFIG"    
}

# =========================
# Menu
# =========================

show_menu() {
    while true; do
        local role
        role=$(load_manager_state 2>/dev/null || true)
        clear_if_interactive
		print_manager_header
		echo ""

        if [ -z "$role" ]; then
            echo -e "${YELLOW}Сервер ещё не инициализирован${NC}"
            echo "8) Инициализация (первый запуск)"
        else
            #echo "Роль сервера: $role"
            echo ""
            if [ "$role" = "standalone" ] || [ "$role" = "entry" ]; then
                echo "1) Добавить пользователя"
                echo "2) Удалить пользователя"
                echo "3) Список пользователей"
                echo "4) Статистика"
                echo "5) Отправить конфиг в телеграм-бота"
		        echo "6) Сгенерировать QR для подключения"
            else
                echo "4) Общая статистика"
                echo "6) Настройки для подключения Entry сервера"
            fi
		    echo "7) Перезапустить xray"
		    echo "8) Проверить конфигурацию Xray"
		    if [ "$role" = "standalone" ] || [ "$role" = "entry" ]; then
                echo "9) Прописать telegram token и userid"
                echo "10) Перегенерировать профиль клиента"
            fi
		    echo "11) Показать состояние связи Entry/Exit"
		    echo "12) Проверить связь Entry/Exit"
        fi
        echo "0) Exit"
        echo ""
        read -r -p "Выберите действие: " choice

        case "$choice" in
            1)
                [ "$role" = "standalone" ] || [ "$role" = "entry" ] || { echo -e "${RED}Недоступно для роли $role${NC}"; pause; continue; }
                add_client ; pause ;;
            2)
                [ "$role" = "standalone" ] || [ "$role" = "entry" ] || { echo -e "${RED}Недоступно для роли $role${NC}"; pause; continue; }
                remove_client_by_uuid ; pause ;;
            3)
                [ "$role" = "standalone" ] || [ "$role" = "entry" ] || { echo -e "${RED}Недоступно для роли $role${NC}"; pause; continue; }
                list_clients_table ; pause ;;
            4) stats_menu ;;
            5)
                [ "$role" = "standalone" ] || [ "$role" = "entry" ] || { echo -e "${RED}Недоступно для роли $role${NC}"; pause; continue; }
                send_config_to_telegram ; pause ;;
			6)
                if [ "$role" = "exit" ]; then
                    show_entry_connection_settings ; pause
                else
                    qr_link_menu ; pause
                fi
				;;
			7) restart_xray ; pause ;;
			8)
                if [ -z "$role" ]; then
                    gen_keys_and_config
                else
                    test_xray_config
                fi
                pause ;;
			9)
                [ "$role" = "standalone" ] || [ "$role" = "entry" ] || { echo -e "${RED}Недоступно для роли $role${NC}"; pause; continue; }
                add_telegram_tokens ; pause ;;
			10)
                [ "$role" = "standalone" ] || [ "$role" = "entry" ] || { echo -e "${RED}Недоступно для роли $role${NC}"; pause; continue; }
                regenerate_client_config ; pause ;;
			11) show_server_link_status ; pause ;;
			12) check_entry_exit_link ; pause ;;
            0) exit 0 ;;
            *) echo -e "${RED}Неверный пункт меню${NC}" ; pause ;;
        esac
    done
}

# =========================
# CLI
# =========================

case "${1:-}" in
    init)
        gen_keys_and_config "${2:-}"
        ;;
    add)
        require_client_role >/dev/null || exit 1
        add_client "${2:-}"
        ;;
    list)
        require_client_role >/dev/null || exit 1
        list_clients_table
        ;;
    remove)
        require_client_role >/dev/null || exit 1
        remove_client_by_uuid "${2:-}"
        ;;
    link)
        require_client_role >/dev/null || exit 1
        generate_link "${2:-}" "${3:-}"
        ;;
    qr-link)
        require_client_role >/dev/null || exit 1
        qr_link_menu
        ;;
    config)
        require_client_role >/dev/null || exit 1
        show_user_config "${2:-}"
        ;;
    regenerate)
        require_client_role >/dev/null || exit 1
        regenerate_client_config "${2:-}" "${3:-}"
        ;;
    entry-settings)
        show_entry_connection_settings
        ;;
    send-telegram)
        require_client_role >/dev/null || exit 1
        send_config_to_telegram "${2:-}"
        ;;
    test-config)
        test_xray_config
        ;;
    link-status)
        show_server_link_status
        ;;
    link-check)
        check_entry_exit_link
        ;;
    restart)
        restart_xray
        ;;
    stat)
        stats_menu
        ;;
    "")
        show_menu
        ;;
    *)
        echo "Использование: $0 [init [standalone|entry|exit]|add <name>|list|remove <uuid>|link <uuid> <name>|qr-link|config <name>|regenerate <name> [masked|plain]|entry-settings|send-telegram <name>|test-config|link-status|link-check|restart|stat]"
        ;;
esac
