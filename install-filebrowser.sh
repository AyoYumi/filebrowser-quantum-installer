#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Interactive Installer: FileBrowser Quantum (gtsteffaniak/filebrowser)
# Supported OS  : Ubuntu / Debian (amd64 & arm64) with systemd
# Default Route : https://<your-domain>/filebrowser/
# ==============================================================================

TMP_BIN=""
trap '[[ -n "${TMP_BIN:-}" ]] && rm -f "${TMP_BIN}"' EXIT

prompt_read() {
  local prompt_text="$1"
  local __resultvar="$2"
  local input_val=""

  if [[ -t 0 ]]; then
    read -r -p "${prompt_text}" input_val
  elif [[ -r /dev/tty ]]; then
    read -r -p "${prompt_text}" input_val < /dev/tty
  else
    echo "ERROR: Interactive input is required, but no terminal (TTY) was detected." >&2
    exit 1
  fi

  printf -v "${__resultvar}" '%s' "${input_val}"
}

yaml_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  printf '%s' "${s}"
}

main() {
  # Capture the invoking non-root user and working directory before/after sudo
  CALLER_USER="${CALLER_USER:-${SUDO_USER:-$(id -un)}}"
  CALLER_PWD="${CALLER_PWD:-$(pwd -P)}"

  if [[ "${EUID}" -ne 0 ]]; then
    if [[ -f "$0" ]] && command -v sudo >/dev/null 2>&1; then
      echo "Root privileges are required for systemd and reverse-proxy setup. Elevating via sudo..."
      exec sudo \
        CALLER_USER="${CALLER_USER}" \
        CALLER_PWD="${CALLER_PWD}" \
        FB_VERSION="${FB_VERSION:-}" \
        FB_PORT="${FB_PORT:-}" \
        INSTALL_DIR="${INSTALL_DIR:-}" \
        TLS_CERT="${TLS_CERT:-}" \
        TLS_KEY="${TLS_KEY:-}" \
        bash "$0" "$@"
    else
      echo "ERROR: Run this script with sudo (e.g., sudo bash install-filebrowser.sh)." >&2
      exit 1
    fi
  fi

  FB_VERSION="${FB_VERSION:-v2.1.1-stable}"
  FB_PORT="${FB_PORT:-8085}"
  INSTALL_DIR="$(realpath -m "${INSTALL_DIR:-/opt/filebrowser}")"
  TLS_CERT="${TLS_CERT:-}"
  TLS_KEY="${TLS_KEY:-}"

  BIN_PATH="/usr/local/bin/filebrowser"
  SERVICE_NAME="filebrowser"
  NGINX_SNIPPET="/etc/nginx/snippets/filebrowser.conf"

  ARCH="$(uname -m)"
  case "${ARCH}" in
    x86_64)  FB_ARCH="linux-amd64" ;;
    aarch64) FB_ARCH="linux-arm64" ;;
    *)
      echo "ERROR: Unsupported CPU architecture '${ARCH}'. Supported: x86_64 (amd64), aarch64 (arm64)." >&2
      exit 1
      ;;
  esac

  echo "=============================================================================="
  echo " FileBrowser Quantum (${FB_VERSION}) Interactive Installer"
  echo "=============================================================================="

  # ----------------------------------------------------------------------------
  # 1. Resolve current Linux user
  # ----------------------------------------------------------------------------
  FB_USER="${CALLER_USER}"
  if [[ "${FB_USER}" == "root" ]]; then
    echo "NOTE: You are logged in directly as 'root' (rather than running sudo from a user account)."
    echo "      Running FileBrowser as a non-root user is safer."
    while true; do
      prompt_read "Enter Linux username to run FileBrowser [root]: " input_user
      input_user="${input_user#"${input_user%%[![:space:]]*}"}"
      input_user="${input_user%"${input_user##*[![:space:]]}"}"
      FB_USER="${input_user:-root}"
      if id -u "${FB_USER}" >/dev/null 2>&1; then
        break
      fi
      echo "Linux user '${FB_USER}' does not exist on this system. Please enter an existing username."
    done
  else
    if ! id -u "${FB_USER}" >/dev/null 2>&1; then
      echo "ERROR: Detected Linux user '${FB_USER}' does not exist on this system." >&2
      exit 1
    fi
    echo "Detected Linux user : ${FB_USER}"
  fi

  FB_GROUP="$(id -gn "${FB_USER}")"
  USER_HOME="$(getent passwd "${FB_USER}" | cut -d: -f6)"

  # ----------------------------------------------------------------------------
  # 2. Ask whether to use the current directory as DATA_DIR
  # ----------------------------------------------------------------------------
  USE_CWD=""
  while true; do
    prompt_read "Use current directory (${CALLER_PWD}) as DATA_DIR? [Y/n]: " yn_cwd
    case "${yn_cwd}" in
      ""|[Yy]|[Yy][Ee][Ss])
        USE_CWD="true"
        break
        ;;
      [Nn]|[Nn][Oo])
        USE_CWD="false"
        break
        ;;
      *)
        echo "Please answer 'y' (yes) or 'n' (no)."
        ;;
    esac
  done

  DATA_DIR=""
  while true; do
    if [[ "${USE_CWD}" == "true" ]]; then
      candidate_dir="$(realpath -m "${CALLER_PWD}")"
      # Reset so any validation error prompts for a custom directory next
      USE_CWD="false"
    else
      prompt_read "Enter the path to use as DATA_DIR: " raw_dir
      raw_dir="${raw_dir#"${raw_dir%%[![:space:]]*}"}"
      raw_dir="${raw_dir%"${raw_dir##*[![:space:]]}"}"

      if [[ -z "${raw_dir}" ]]; then
        echo "Directory path cannot be empty."
        continue
      fi

      # Expand ~ against FB_USER's home directory
      if [[ "${raw_dir}" == "~" ]]; then
        raw_dir="${USER_HOME}"
      elif [[ "${raw_dir}" == "~/"* ]]; then
        raw_dir="${USER_HOME}/${raw_dir#\~/}"
      elif [[ "${raw_dir}" != /* ]]; then
        raw_dir="${CALLER_PWD}/${raw_dir}"
      fi

      candidate_dir="$(realpath -m "${raw_dir}")"
    fi

    if [[ "${candidate_dir}" == "/" ]]; then
      echo "Refusing to expose '/' (filesystem root). Please choose a specific directory."
      continue
    fi

    if [[ "${candidate_dir}" == "${INSTALL_DIR}" || "${candidate_dir}" == "${INSTALL_DIR}/"* ]]; then
      echo "DATA_DIR cannot be inside INSTALL_DIR (${INSTALL_DIR}), where config.yaml and the database are stored."
      continue
    fi

    if [[ ! -d "${candidate_dir}" ]]; then
      prompt_read "Directory '${candidate_dir}' does not exist. Create it now (owned by ${FB_USER})? [Y/n]: " yn_mkdir
      case "${yn_mkdir}" in
        ""|[Yy]|[Yy][Ee][Ss])
          mkdir -p "${candidate_dir}"
          chown "${FB_USER}:${FB_GROUP}" "${candidate_dir}"
          chmod 750 "${candidate_dir}"
          ;;
        *)
          continue
          ;;
      esac
    fi

    if ! runuser -u "${FB_USER}" -- test -r "${candidate_dir}" -a -x "${candidate_dir}"; then
      echo "User '${FB_USER}' does not have read/traverse access to '${candidate_dir}'."
      echo "Choose another directory or grant '${FB_USER}' permissions first."
      continue
    fi

    if ! runuser -u "${FB_USER}" -- test -w "${candidate_dir}"; then
      prompt_read "NOTE: '${FB_USER}' only has read-only access to '${candidate_dir}'. Continue anyway? [y/N]: " yn_ro
      case "${yn_ro}" in
        [Yy]|[Yy][Ee][Ss]) ;;
        *) continue ;;
      esac
    fi

    DATA_DIR="${candidate_dir}"
    break
  done

  # ----------------------------------------------------------------------------
  # 3. Ask for the domain (defaults to /filebrowser subpath)
  # ----------------------------------------------------------------------------
  DOMAIN=""
  SUBPATH="/filebrowser"
  while true; do
    prompt_read "Enter your domain (e.g., example.com for https://example.com/filebrowser): " raw_domain
    raw_domain="${raw_domain#"${raw_domain%%[![:space:]]*}"}"
    raw_domain="${raw_domain%"${raw_domain##*[![:space:]]}"}"
    raw_domain="${raw_domain#http://}"
    raw_domain="${raw_domain#https://}"
    raw_domain="${raw_domain%/}"

    if [[ -z "${raw_domain}" ]]; then
      echo "Domain cannot be empty."
      continue
    fi

    if [[ "${raw_domain}" == */* ]]; then
      DOMAIN="${raw_domain%%/*}"
      SUBPATH="/${raw_domain#*/}"
      SUBPATH="${SUBPATH%/}"
    else
      DOMAIN="${raw_domain}"
      SUBPATH="/filebrowser"
    fi

    DOMAIN="${DOMAIN,,}"

    if [[ ! "${DOMAIN}" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$ ]]; then
      echo "Invalid domain '${DOMAIN}'. Enter a valid domain name such as example.com."
      continue
    fi

    if [[ -z "${SUBPATH}" || "${SUBPATH}" == "/" || ! "${SUBPATH}" =~ ^/[A-Za-z0-9._/-]+$ || "${SUBPATH}" == *".."* || "${SUBPATH}" == *"//"* ]]; then
      echo "Invalid URL subpath '${SUBPATH}'. Use a clean subpath such as /filebrowser."
      continue
    fi

    break
  done

  echo ""
  echo "------------------------------------------------------------------------------"
  echo " Installation Summary"
  echo "------------------------------------------------------------------------------"
  echo " Public URL     : https://${DOMAIN}${SUBPATH}/"
  echo " Linux User     : ${FB_USER}:${FB_GROUP}"
  echo " Data Directory : ${DATA_DIR}"
  echo " App Directory  : ${INSTALL_DIR}"
  echo " Local Upstream : 127.0.0.1:${FB_PORT}"
  echo "------------------------------------------------------------------------------"
  prompt_read "Proceed with installation? [Y/n]: " yn_proceed
  case "${yn_proceed}" in
    ""|[Yy]|[Yy][Ee][Ss]) ;;
    *)
      echo "Installation cancelled."
      exit 0
      ;;
  esac
  echo ""

  # ----------------------------------------------------------------------------
  # Step 1: System Dependencies
  # ----------------------------------------------------------------------------
  echo "[1/6] Checking required packages..."
  export DEBIAN_FRONTEND=noninteractive
  NEED_PKGS=()
  command -v curl >/dev/null 2>&1 || NEED_PKGS+=("curl")
  command -v python3 >/dev/null 2>&1 || NEED_PKGS+=("python3")
  dpkg -s ca-certificates >/dev/null 2>&1 || NEED_PKGS+=("ca-certificates")

  if [[ "${#NEED_PKGS[@]}" -gt 0 ]]; then
    apt-get update -qq </dev/null
    apt-get install -y -qq "${NEED_PKGS[@]}" </dev/null
  fi

  # ----------------------------------------------------------------------------
  # Step 2: Application Directories (leaves existing DATA_DIR permissions intact)
  # ----------------------------------------------------------------------------
  echo "[2/6] Preparing application directories in ${INSTALL_DIR}..."
  mkdir -p "${INSTALL_DIR}/data" "${INSTALL_DIR}/cache" "${INSTALL_DIR}/backups"
  chown -R "${FB_USER}:${FB_GROUP}" "${INSTALL_DIR}"
  chmod 750 "${INSTALL_DIR}"

  # ----------------------------------------------------------------------------
  # Step 3: Download & Verify Binary
  # ----------------------------------------------------------------------------
  DOWNLOAD_URL="https://github.com/gtsteffaniak/filebrowser/releases/download/${FB_VERSION}/${FB_ARCH}-filebrowser"
  echo "[3/6] Downloading FileBrowser Quantum ${FB_VERSION} (${FB_ARCH})..."
  TMP_BIN="$(mktemp)"

  curl -fL --retry 3 --connect-timeout 15 -o "${TMP_BIN}" "${DOWNLOAD_URL}"

  if ! python3 -c 'import sys; sys.exit(0 if open(sys.argv[1], "rb").read(4) == b"\x7fELF" else 1)' "${TMP_BIN}"; then
    echo "ERROR: Downloaded binary failed ELF header verification." >&2
    exit 1
  fi

  install -o root -g root -m 0755 "${TMP_BIN}" "${BIN_PATH}"

  # ----------------------------------------------------------------------------
  # Step 4: Write config.yaml
  # ----------------------------------------------------------------------------
  DB_FILE="${INSTALL_DIR}/data/filebrowser.sqlite"
  IS_NEW_DB="true"
  [[ -f "${DB_FILE}" ]] && IS_NEW_DB="false"

  CONFIG_FILE="${INSTALL_DIR}/config.yaml"
  echo "[4/6] Writing ${CONFIG_FILE}..."
  if [[ -f "${CONFIG_FILE}" ]]; then
    cp -a "${CONFIG_FILE}" "${INSTALL_DIR}/backups/config.yaml.$(date +%Y%m%d%H%M%S).bak"
  fi

  SOURCE_NAME="$(basename "${DATA_DIR}")"
  [[ -z "${SOURCE_NAME}" ]] && SOURCE_NAME="files"

  YAML_DATA_DIR="$(yaml_escape "${DATA_DIR}")"
  YAML_SOURCE_NAME="$(yaml_escape "${SOURCE_NAME}")"
  YAML_DB_FILE="$(yaml_escape "${DB_FILE}")"
  YAML_CACHE_DIR="$(yaml_escape "${INSTALL_DIR}/cache")"

  cat > "${CONFIG_FILE}" <<EOF
http:
  listen: "127.0.0.1"
  port: ${FB_PORT}
  baseURL: "${SUBPATH}"
  externalUrl: "https://${DOMAIN}"
  trustProxyHeaders: true
  trustedProxies:
    - "127.0.0.1"

server:
  database:
    path: "${YAML_DB_FILE}"
  cacheDir: "${YAML_CACHE_DIR}"
  sources:
    - name: "${YAML_SOURCE_NAME}"
      path: "${YAML_DATA_DIR}"
      config:
        defaultEnabled: true
        rules:
          - folderName: ".ssh"
          - folderName: ".gnupg"
          - folderPath: ".cache"

auth:
  adminUsername: "admin"
  methods:
    password:
      enabled: true
EOF

  chown "${FB_USER}:${FB_GROUP}" "${CONFIG_FILE}"
  chmod 600 "${CONFIG_FILE}"

  # ----------------------------------------------------------------------------
  # Step 5: Configure & Start systemd Service
  # ----------------------------------------------------------------------------
  SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
  echo "[5/6] Configuring and starting ${SERVICE_NAME}.service as '${FB_USER}'..."

  INACCESSIBLE_ARGS=""
  if [[ -n "${USER_HOME}" && "${USER_HOME}" != "/" ]]; then
    INACCESSIBLE_ARGS="\"-${USER_HOME}/.ssh\" \"-${USER_HOME}/.gnupg\""
  fi
  if [[ "${DATA_DIR}" != "${USER_HOME}" ]]; then
    INACCESSIBLE_ARGS="${INACCESSIBLE_ARGS} \"-${DATA_DIR}/.ssh\" \"-${DATA_DIR}/.gnupg\""
  fi

  cat > "${SERVICE_FILE}" <<EOF
[Unit]
Description=FileBrowser Quantum (${DOMAIN}${SUBPATH})
After=network.target

[Service]
Type=simple
User=${FB_USER}
Group=${FB_GROUP}
WorkingDirectory=${INSTALL_DIR}
ExecStart=${BIN_PATH} -c ${CONFIG_FILE}
Restart=on-failure
RestartSec=5
NoNewPrivileges=true
PrivateTmp=true
InaccessiblePaths=${INACCESSIBLE_ARGS# }

[Install]
WantedBy=multi-user.target
EOF

  systemctl daemon-reload
  systemctl enable "${SERVICE_NAME}" >/dev/null
  systemctl restart "${SERVICE_NAME}"

  READY="false"
  for _ in {1..15}; do
    if curl -s -o /dev/null "http://127.0.0.1:${FB_PORT}${SUBPATH}/"; then
      READY="true"
      break
    fi
    sleep 1
  done

  if [[ "${READY}" != "true" ]] || ! systemctl is-active --quiet "${SERVICE_NAME}"; then
    echo "ERROR: ${SERVICE_NAME} did not start cleanly. Recent systemd logs:" >&2
    journalctl -u "${SERVICE_NAME}" -n 30 --no-pager >&2
    exit 1
  fi

  # ----------------------------------------------------------------------------
  # Step 6: Configure Reverse Proxy
  # ----------------------------------------------------------------------------
  echo "[6/6] Configuring reverse proxy for https://${DOMAIN}${SUBPATH}/..."
  PROXY_STATUS="manual"

  if command -v nginx >/dev/null 2>&1; then
    mkdir -p /etc/nginx/snippets
    cat > "${NGINX_SNIPPET}" <<EOF
location = ${SUBPATH} {
    return 301 https://\$host${SUBPATH}/;
}

location ^~ ${SUBPATH}/ {
    proxy_pass http://127.0.0.1:${FB_PORT};
    proxy_http_version 1.1;

    proxy_set_header Host \$host;
    proxy_set_header X-Real-IP \$remote_addr;
    proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto \$scheme;
    proxy_set_header X-Forwarded-Host \$host;

    proxy_buffering off;
    proxy_request_buffering off;
    client_max_body_size 10G;
    proxy_read_timeout 3600s;
    proxy_send_timeout 3600s;
}
EOF

    PATCH_RESULT="$(python3 - "${DOMAIN}" "${SUBPATH}" "${NGINX_SNIPPET}" "${INSTALL_DIR}/backups" <<'PY'
import glob, os, re, shutil, sys, time

domain, subpath, snippet, backup_dir = sys.argv[1:5]

candidates = sorted(set(
    os.path.realpath(p)
    for pattern in ("/etc/nginx/sites-enabled/*", "/etc/nginx/conf.d/*.conf")
    for p in glob.glob(pattern)
    if os.path.isfile(p)
))

def strip_comments(s):
    return re.sub(r'#.*', '', s)

def find_server_blocks(text):
    blocks = []
    i, n = 0, len(text)
    while i < n:
        if text[i] == '#':
            nl = text.find('\n', i)
            i = n if nl == -1 else nl + 1
            continue
        if text[i] in ('"', "'"):
            q = text[i]
            i += 1
            while i < n and text[i] != q:
                if text[i] == '\\':
                    i += 1
                i += 1
            i += 1
            continue
        m = re.match(r'\bserver\s*\{', text[i:])
        if m and (i == 0 or not (text[i-1].isalnum() or text[i-1] == '_')):
            start = i
            j = i + m.end() - 1
            depth = 0
            while j < n:
                c = text[j]
                if c == '#':
                    nl = text.find('\n', j)
                    j = n if nl == -1 else nl + 1
                    continue
                if c in ('"', "'"):
                    q = c
                    j += 1
                    while j < n and text[j] != q:
                        if text[j] == '\\':
                            j += 1
                        j += 1
                    j += 1
                    continue
                if c == '{':
                    depth += 1
                elif c == '}':
                    depth -= 1
                    if depth == 0:
                        blocks.append((start, j))
                        i = j + 1
                        break
                j += 1
            else:
                break
            continue
        i += 1
    return blocks

domain_re = re.compile(r'(?m)^\s*server_name\b[^;]*\b' + re.escape(domain) + r'(?=\s|;)')
ssl_re = re.compile(r'(?m)^\s*(listen\b[^;]*\b(443|ssl)\b|ssl_certificate\b)')

for path in candidates:
    with open(path, 'r', encoding='utf-8', errors='surrogateescape') as f:
        content = f.read()
    for start, end in find_server_blocks(content):
        block = content[start:end+1]
        clean = strip_comments(block)
        if domain_re.search(clean) and ssl_re.search(clean):
            if snippet in clean or f"location ^~ {subpath}/" in clean or f"location {subpath}/" in clean:
                print(f"ALREADY|{path}")
                sys.exit(0)
            ts = time.strftime("%Y%m%d%H%M%S")
            bak = os.path.join(backup_dir, f"{os.path.basename(path)}.{ts}.bak")
            shutil.copy2(path, bak)
            updated = content[:end] + f"\n    include {snippet};\n" + content[end:]
            with open(path, 'w', encoding='utf-8', errors='surrogateescape') as f:
                f.write(updated)
            print(f"UPDATED|{path}|{bak}")
            sys.exit(0)

print("NOT_FOUND")
PY
)"

    IFS='|' read -r STATUS TARGET_VHOST BAK_FILE <<< "${PATCH_RESULT}"

    if [[ "${STATUS}" == "UPDATED" ]]; then
      if nginx -t >/dev/null 2>&1; then
        systemctl reload nginx
        PROXY_STATUS="nginx-patched (${TARGET_VHOST})"
      else
        cp -a "${BAK_FILE}" "${TARGET_VHOST}"
        echo "WARNING: 'nginx -t' failed after editing ${TARGET_VHOST}; restored backup." >&2
      fi
    elif [[ "${STATUS}" == "ALREADY" ]]; then
      nginx -t >/dev/null 2>&1 && systemctl reload nginx
      PROXY_STATUS="nginx-existing (${TARGET_VHOST})"
    elif [[ "${STATUS}" == "NOT_FOUND" ]]; then
      if [[ -z "${TLS_CERT}" && -f "/etc/letsencrypt/live/${DOMAIN}/fullchain.pem" ]]; then
        TLS_CERT="/etc/letsencrypt/live/${DOMAIN}/fullchain.pem"
        TLS_KEY="/etc/letsencrypt/live/${DOMAIN}/privkey.pem"
      fi

      if [[ -n "${TLS_CERT}" && -n "${TLS_KEY}" && -f "${TLS_CERT}" && -f "${TLS_KEY}" ]]; then
        NEW_VHOST="/etc/nginx/conf.d/${DOMAIN}.conf"
        if [[ -d "/etc/nginx/sites-available" && -d "/etc/nginx/sites-enabled" ]]; then
          NEW_VHOST="/etc/nginx/sites-available/${DOMAIN}.conf"
        fi
        cat > "${NEW_VHOST}" <<EOF
server {
    listen 80;
    listen [::]:80;
    server_name ${DOMAIN};
    return 301 https://\$host\$request_uri;
}

server {
    listen 443 ssl http2;
    listen [::]:443 ssl http2;
    server_name ${DOMAIN};

    ssl_certificate ${TLS_CERT};
    ssl_certificate_key ${TLS_KEY};

    include ${NGINX_SNIPPET};
}
EOF
        if [[ "${NEW_VHOST}" == /etc/nginx/sites-available/* ]]; then
          ln -sf "${NEW_VHOST}" "/etc/nginx/sites-enabled/${DOMAIN}.conf"
        fi
        if nginx -t >/dev/null 2>&1; then
          systemctl reload nginx
          PROXY_STATUS="nginx-created (${NEW_VHOST})"
        else
          rm -f "/etc/nginx/sites-enabled/${DOMAIN}.conf" "${NEW_VHOST}"
          echo "WARNING: Generated Nginx config failed validation and was removed." >&2
        fi
      fi
    fi
  fi

  ADMIN_PASS_LOG=""
  if [[ "${IS_NEW_DB}" == "true" ]]; then
    for _ in {1..5}; do
      ADMIN_PASS_LOG="$(journalctl -u "${SERVICE_NAME}" --no-pager | grep -i "initial admin password" | tail -n 1 || true)"
      [[ -n "${ADMIN_PASS_LOG}" ]] && break
      sleep 1
    done
  fi

  echo ""
  echo "=============================================================================="
  echo " FileBrowser Quantum (${FB_VERSION}) Setup Complete"
  echo "=============================================================================="
  echo " Public URL      : https://${DOMAIN}${SUBPATH}/"
  echo " Local Upstream  : http://127.0.0.1:${FB_PORT}${SUBPATH}/"
  echo " Service User    : ${FB_USER}:${FB_GROUP}"
  echo " Shared Files Dir: ${DATA_DIR}"
  echo " Config File     : ${CONFIG_FILE}"
  echo " Reverse Proxy   : ${PROXY_STATUS}"
  echo " Admin Username  : admin"
  if [[ "${IS_NEW_DB}" == "true" ]]; then
    if [[ -n "${ADMIN_PASS_LOG}" ]]; then
      echo " Initial Password: ${ADMIN_PASS_LOG}"
    else
      echo " Initial Password: Run 'sudo journalctl -u ${SERVICE_NAME} --no-pager | grep -i \"initial admin password\"'"
    fi
    echo " (You are prompted to change this password on first login.)"
  else
    echo " Database        : Existing SQLite database preserved (password unchanged)."
  fi

  if [[ "${PROXY_STATUS}" == "manual" ]]; then
    echo ""
    echo " ACTION NEEDED — Add this route to your existing HTTPS reverse proxy for ${DOMAIN}:"
    if command -v nginx >/dev/null 2>&1; then
      echo "   Nginx (inside your 443 SSL server block for ${DOMAIN}):"
      echo "     include ${NGINX_SNIPPET};"
      echo "   Then run: sudo nginx -t && sudo systemctl reload nginx"
    elif command -v caddy >/dev/null 2>&1; then
      echo "   Caddyfile (inside your '${DOMAIN} { ... }' block):"
      echo "     redir ${SUBPATH} ${SUBPATH}/ 308"
      echo "     handle ${SUBPATH}/* {"
      echo "         reverse_proxy 127.0.0.1:${FB_PORT} {"
      echo "             flush_interval -1"
      echo "         }"
      echo "     }"
      echo "   Then run: sudo systemctl reload caddy"
    else
      echo "   Forward '${SUBPATH}' and '${SUBPATH}/*' (preserving the '${SUBPATH}' prefix)"
      echo "   to http://127.0.0.1:${FB_PORT} with Host, X-Forwarded-For, and X-Forwarded-Proto headers."
    fi
  fi
  echo "=============================================================================="
}

main "$@"