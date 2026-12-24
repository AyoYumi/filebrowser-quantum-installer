<div align="center">

  <img width="150" alt="FileBrowser Quantum logo" src="https://github.com/user-attachments/assets/c40b22c9-33da-47b7-bc4c-ce69bb5cc174">
  <h3>FileBrowser Quantum Interactive Installer</h3>
  The best free self-hosted web-based file manager.
  <br/><br/>
  <img width="600" alt="FileBrowser Quantum file listing in dark mode" src="https://filebrowserquantum.com/images/generated/listing/view-mode-normal-dark.jpg">
</div>

# About

An interactive Bash script that automates installing and configuring **[FileBrowser Quantum](https://github.com/gtsteffaniak/filebrowser)** (`gtsteffaniak/filebrowser`) as a `systemd` service on Ubuntu and Debian servers (`amd64` and `arm64`), exposed behind an HTTPS reverse proxy under `/filebrowser` (or a custom subpath).

## Why This Script?

Setting up FileBrowser Quantum v2.x behind an existing TLS domain typically requires manually crafting a v2 `config.yaml` schema, configuring subpath proxy headers so share links resolve properly, tuning reverse-proxy upload buffering, and matching Linux user permissions so browser uploads do not break SSH/terminal file ownership.

This installer handles that workflow interactively in under a minute:

- **Preserves Native File Ownership:** Automatically detects your invoking Linux user (`SUDO_USER`) and runs `filebrowser.service` under that account without running destructive `chown` or `chmod` commands on your existing data folder.
- **Credential Folder Protection:** Excludes `.ssh`, `.gnupg`, and `.cache` in FileBrowser Quantum's source indexing rules and masks `.ssh` and `.gnupg` at the kernel mount-namespace level using `systemd` `InaccessiblePaths`.
- **Subpath-Ready v2 Configuration:** Configures `http.baseURL`, `http.externalUrl`, and `http.trustProxyHeaders` in `/opt/filebrowser/config.yaml` so UI assets and public share links work cleanly behind `https://yourdomain.com/filebrowser/`.
- **Safe Nginx SSL Integration:** Automatically backs up and patches an existing Nginx `443` SSL server block for your domain (disabling proxy buffering for real-time Server-Sent Events and allowing `10G` uploads), validates with `nginx -t` before reloading, and prints ready-to-paste snippets if you use Caddy or a custom proxy layout.
- **Multi-Architecture Verification:** Supports both `x86_64` (`amd64`) and `aarch64` (`arm64`) Linux servers and verifies the downloaded binary's ELF header before installing.

---

## Prerequisites

- **OS:** Ubuntu or Debian server using `systemd` (`amd64` or `arm64`).
- **Privileges:** A user account with `sudo` access.
- **Domain & TLS:** A domain pointed at your server with an active TLS/SSL certificate (e.g., via Nginx + Certbot/Let's Encrypt, Caddy, or custom certificates).

---

## Quick Start

### Option 1: One-Line Interactive Install

Navigate to the folder you want to expose (or any directory if you plan to type a custom path) and run:

```bash
curl -fsSL [https://raw.githubusercontent.com/YOUR_USERNAME/filebrowser-quantum-installer/main/install-filebrowser.sh](https://raw.githubusercontent.com/YOUR_USERNAME/filebrowser-quantum-installer/main/install-filebrowser.sh) | sudo bash
```

### Option 2: Clone and Run Locally

```bash
git clone [https://github.com/YOUR_USERNAME/filebrowser-quantum-installer.git](https://github.com/YOUR_USERNAME/filebrowser-quantum-installer.git)
cd filebrowser-quantum-installer
chmod +x install-filebrowser.sh
sudo ./install-filebrowser.sh
```

*(If you run `./install-filebrowser.sh` without `sudo`, the script captures your current user and working directory and prompts to elevate via `sudo` automatically.)*

---

## Interactive Prompts Walkthrough

When launched, the script walks through three quick questions before making changes:

1. **Linux User Detection**
   - Uses your invoking non-root Linux account automatically when run via `sudo`.
   - If you are logged directly into a raw `root` shell, it warns you and lets you specify a non-root username.
2. **Data Directory (`DATA_DIR`)**
   - Asks: `Use current directory (...) as DATA_DIR? [Y/n]:`
   - Press **Enter** (`Y`) to share your current folder, or type `n` to enter any custom path (supports `~/` home expansion and offers to create the directory if it does not exist yet).
3. **Domain & Subpath**
   - Asks: `Enter your domain (e.g., example.com for https://example.com/filebrowser):`
   - Entering `example.com` configures `https://example.com/filebrowser/`.
   - Entering `example.com/files` configures `https://example.com/files/` instead.

Before installing packages or writing files, the script displays an **Installation Summary** for confirmation.

---

## First Login

To prevent service restarts from overwriting password changes made in the web UI, the script does not hardcode an admin password in `config.yaml`. On a fresh database, FileBrowser Quantum generates a random one-time password for the `admin` user and prints it at the end of the script output.

If you need to look up that initial password again before your first login, run:

```bash
sudo journalctl -u filebrowser --no-pager | grep -i "initial admin password"
```

Sign in at `https://yourdomain.com/filebrowser/` with username `admin` and change your password when prompted.

---

## Optional Environment Overrides

You can customize default versions, ports, or paths by passing environment variables when running the script:

| Variable | Default | Description |
| :--- | :--- | :--- |
| `FB_VERSION` | `v2.1.1-stable` | Release tag from `gtsteffaniak/filebrowser` to install |
| `FB_PORT` | `8085` | Local loopback port (`127.0.0.1`) for the backend service |
| `INSTALL_DIR` | `/opt/filebrowser` | Directory for `config.yaml`, SQLite database, cache, and backups |
| `TLS_CERT` | *(auto-detected)* | Path to TLS certificate `fullchain.pem` (used only if creating a new Nginx vhost) |
| `TLS_KEY` | *(auto-detected)* | Path to TLS private key `privkey.pem` (used only if creating a new Nginx vhost) |

Example override:

```bash
sudo FB_PORT=8090 FB_VERSION="v2.1.1-stable" ./install-filebrowser.sh
```

---

## File Locations & Service Management

- **Binary:** `/usr/local/bin/filebrowser`
- **Configuration:** `/opt/filebrowser/config.yaml`
- **SQLite Database:** `/opt/filebrowser/data/filebrowser.sqlite`
- **Config & Nginx Backups:** `/opt/filebrowser/backups/`
- **Nginx Route Snippet:** `/etc/nginx/snippets/filebrowser.conf`
- **Systemd Unit:** `/etc/systemd/system/filebrowser.service`

Common `systemd` commands:

```bash
# Check service status
sudo systemctl status filebrowser

# Restart after editing /opt/filebrowser/config.yaml
sudo systemctl restart filebrowser

# Follow live logs
sudo journalctl -u filebrowser -f
```

---

## Credits

- Built for **[FileBrowser Quantum](https://github.com/gtsteffaniak/filebrowser)** by [@gtsteffaniak](https://github.com/gtsteffaniak).
