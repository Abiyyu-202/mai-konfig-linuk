#!/usr/bin/env bash
# ==============================================================================
# Setup LAMP Stack (Apache, PHP, MariaDB, phpMyAdmin) on CachyOS / Arch Linux
# Konfigurasi phpMyAdmin: Username 'root', Password kosong (seperti XAMPP Windows)
# ==============================================================================

set -e

# Pastikan dijalankan sebagai root
if [ "$EUID" -ne 0 ]; then
  echo ""
  echo "❌ [ERROR] Skrip ini membutuhkan hak akses root."
  echo "Silakan jalankan dengan sudo:"
  echo "   sudo $0"
  echo ""
  exit 1
fi

echo "=========================================================="
echo "🚀 Memulai Instalasi & Konfigurasi LAMP Stack..."
echo "=========================================================="

# 1. Update repositori dan install paket
echo ""
echo "==> [1/6] Menginstal paket (apache, php, php-fpm, php-gd, mariadb, phpmyadmin)..."
pacman -Sy --needed --noconfirm apache php php-fpm php-gd mariadb phpmyadmin openssl

# 2. Inisialisasi dan jalankan MariaDB
echo ""
echo "==> [2/6] Menyiapkan layanan MariaDB..."
if [ ! -d "/var/lib/mysql/mysql" ]; then
  echo "Inisialisasi direktori database MariaDB..."
  mariadb-install-db --user=mysql --basedir=/usr --datadir=/var/lib/mysql
fi

systemctl enable mariadb.service
systemctl restart mariadb.service

echo "Menunggu MariaDB aktif..."
until mariadb-admin ping --silent 2>/dev/null; do
  sleep 1
done

# Konfigurasi root MariaDB tanpa password (seperti di XAMPP Windows)
echo "Mengonfigurasi user root MariaDB (password kosong)..."
mariadb -u root <<'SQLEOF' || true
ALTER USER 'root'@'localhost' IDENTIFIED VIA mysql_native_password USING '' OR unix_socket;
CREATE USER IF NOT EXISTS 'root'@'127.0.0.1' IDENTIFIED VIA mysql_native_password USING '';
ALTER USER 'root'@'127.0.0.1' IDENTIFIED VIA mysql_native_password USING '';
GRANT ALL PRIVILEGES ON *.* TO 'root'@'localhost' WITH GRANT OPTION;
GRANT ALL PRIVILEGES ON *.* TO 'root'@'127.0.0.1' WITH GRANT OPTION;
FLUSH PRIVILEGES;
SQLEOF

# Fallback untuk memastikan password kosong aktif
mariadb -u root -e "ALTER USER 'root'@'localhost' IDENTIFIED BY ''; CREATE USER IF NOT EXISTS 'root'@'127.0.0.1' IDENTIFIED BY ''; ALTER USER 'root'@'127.0.0.1' IDENTIFIED BY ''; GRANT ALL PRIVILEGES ON *.* TO 'root'@'localhost' WITH GRANT OPTION; GRANT ALL PRIVILEGES ON *.* TO 'root'@'127.0.0.1' WITH GRANT OPTION; FLUSH PRIVILEGES;" 2>/dev/null || true

# 3. Konfigurasi PHP (/etc/php/php.ini)
echo ""
echo "==> [3/6] Mengonfigurasi /etc/php/php.ini..."
PHP_INI="/etc/php/php.ini"
if [ -f "$PHP_INI" ]; then
  # Aktifkan ekstensi yang wajib untuk phpMyAdmin dan web development
  sed -i 's///g' "$PHP_INI"
  for ext in bz2 curl iconv mysqli pdo_mysql gd zip; do
    sed -i "s/^;extension=$ext/extension=$ext/" "$PHP_INI"
    if ! grep -E "^extension=$ext" "$PHP_INI" >/dev/null; then
      echo "extension=$ext" >>"$PHP_INI"
    fi
  done

  # Pastikan socket MariaDB mengarah ke /run/mysqld/mysqld.sock
  sed -i -E 's|^;?\s*pdo_mysql.default_socket\s*=.*|pdo_mysql.default_socket = /run/mysqld/mysqld.sock|' "$PHP_INI"
  sed -i -E 's|^;?\s*mysqli.default_socket\s*=.*|mysqli.default_socket = /run/mysqld/mysqld.sock|' "$PHP_INI"

  # Batas upload & memori mirip XAMPP
  sed -i 's/^upload_max_filesize = .*/upload_max_filesize = 64M/' "$PHP_INI"
  sed -i 's/^post_max_size = .*/post_max_size = 64M/' "$PHP_INI"
  sed -i 's/^memory_limit = .*/memory_limit = 256M/' "$PHP_INI"

  # Pastikan open_basedir tidak memblokir direktori webapps jika diaktifkan
  if grep -E '^\s*open_basedir\s*=' "$PHP_INI" >/dev/null; then
    sed -i 's|^\s*open_basedir\s*=.*|open_basedir = /srv/http/:/home/:/tmp/:/usr/share/webapps/:/etc/webapps/|' "$PHP_INI"
  fi
fi

# 4. Konfigurasi PHP-FPM
echo ""
echo "==> [4/6] Mengonfigurasi & mengaktifkan PHP-FPM..."
systemctl enable php-fpm.service
systemctl restart php-fpm.service

# 5. Konfigurasi Apache (httpd)
echo ""
echo "==> [5/6] Mengonfigurasi Apache HTTPD..."
HTTPD_CONF="/etc/httpd/conf/httpd.conf"

# Hilangkan warning ServerName
if ! grep -E "^\s*ServerName\s+" "$HTTPD_CONF" >/dev/null; then
  if grep -q "^#ServerName www.example.com:80" "$HTTPD_CONF"; then
    sed -i 's/^#ServerName www.example.com:80/ServerName localhost:80/' "$HTTPD_CONF"
  else
    echo "ServerName localhost:80" >>"$HTTPD_CONF"
  fi
fi

# Aktifkan modul proxy & proxy_fcgi untuk PHP-FPM
sed -i 's/^#LoadModule proxy_module modules\/mod_proxy.so/LoadModule proxy_module modules\/mod_proxy.so/' "$HTTPD_CONF"
sed -i 's/^#LoadModule proxy_fcgi_module modules\/mod_proxy_fcgi.so/LoadModule proxy_fcgi_module modules\/mod_proxy_fcgi.so/' "$HTTPD_CONF"
sed -i 's///g' "$HTTPD_CONF"
if ! grep -q "^LoadModule proxy_module modules/mod_proxy.so" "$HTTPD_CONF"; then
  sed -i '/LoadModule version_module/a LoadModule proxy_module modules/mod_proxy.so
LoadModule proxy_fcgi_module modules/mod_proxy_fcgi.so' "$HTTPD_CONF"
fi

# Ubah DirectoryIndex agar memprioritaskan index.php
sed -i 's/DirectoryIndex index.html/DirectoryIndex index.php index.html/' "$HTTPD_CONF"

# Buat konfigurasi handler PHP-FPM di Apache
cat <<'CFG_FPM' >/etc/httpd/conf/extra/php-fpm.conf
# Konfigurasi PHP-FPM FastCGI Handler
<FilesMatch \.php$>
    SetHandler "proxy:unix:/run/php-fpm/php-fpm.sock|fcgi://localhost/"
</FilesMatch>
CFG_FPM

# Buat konfigurasi Alias untuk phpMyAdmin
cat <<'CFG_PMA' >/etc/httpd/conf/extra/phpmyadmin.conf
# Konfigurasi phpMyAdmin untuk Apache
Alias /phpmyadmin "/usr/share/webapps/phpMyAdmin"
<Directory "/usr/share/webapps/phpMyAdmin">
    DirectoryIndex index.php
    AllowOverride All
    Options FollowSymlinks
    Require all granted
</Directory>
CFG_PMA

# Include konfigurasi php-fpm dan phpmyadmin ke httpd.conf jika belum ada
if ! grep -q "conf/extra/php-fpm.conf" "$HTTPD_CONF"; then
  echo "Include conf/extra/php-fpm.conf" >>"$HTTPD_CONF"
fi

if ! grep -q "conf/extra/phpmyadmin.conf" "$HTTPD_CONF"; then
  echo "Include conf/extra/phpmyadmin.conf" >>"$HTTPD_CONF"
fi

# 6. Konfigurasi phpMyAdmin (config.inc.php)
echo ""
echo "==> [6/6] Menyiapkan konfigurasi phpMyAdmin (AllowNoPassword = true)..."
mkdir -p /etc/webapps/phpmyadmin
mkdir -p /var/lib/phpmyadmin/tmp
chown -R http:http /var/lib/phpmyadmin
chmod -R 775 /var/lib/phpmyadmin

# Buat blowfish secret acak sepanjang 32+ karakter
BLOWFISH_SECRET=$(openssl rand -hex 16)

cat <<CFG_INC >/etc/webapps/phpmyadmin/config.inc.php
<?php
/**
 * Konfigurasi phpMyAdmin (Mode XAMPP Windows: root tanpa password)
 */
\$cfg['blowfish_secret'] = '${BLOWFISH_SECRET}';

\$i = 0;
\$i++;

/* Authentication type: cookie (Username: root, Password: kosong) */
\$cfg['Servers'][\$i]['auth_type'] = 'cookie';
\$cfg['Servers'][\$i]['host'] = 'localhost';
\$cfg['Servers'][\$i]['compress'] = false;

/* Mengizinkan login root dengan password KOSONG (seperti di XAMPP Windows) */
\$cfg['Servers'][\$i]['AllowNoPassword'] = true;

/* Nilai default user root */
\$cfg['Servers'][\$i]['user'] = 'root';

/* Direktori temporary */
\$cfg['UploadDir'] = '';
\$cfg['SaveDir'] = '';
\$cfg['TempDir'] = '/var/lib/phpmyadmin/tmp';
CFG_INC

chmod 644 /etc/webapps/phpmyadmin/config.inc.php
ln -sf /etc/webapps/phpmyadmin/config.inc.php /usr/share/webapps/phpMyAdmin/config.inc.php

# Buat file index.php dashboard di DocumentRoot (/srv/http)
mkdir -p /srv/http
cat <<'CFG_INDEX' >/srv/http/index.php
<?php
// Localhost Development Hub
// Anti-AI-slop, clean engineering dashboard

// Handle phpinfo modal / direct view if requested
if (isset($_GET['action']) && $_GET['action'] === 'phpinfo') {
    phpinfo();
    exit;
}

// Service checks
$serverSoftware = $_SERVER['SERVER_SOFTWARE'] ?? 'Apache';
$phpVersion = PHP_VERSION;
$phpSapi = php_sapi_name();
$docRoot = $_SERVER['DOCUMENT_ROOT'] ?? '/srv/http';

// Test Database Connection
$dbConnected = false;
$dbVersion = 'Unknown';
$dbError = null;
$databases = [];

try {
    $mysqli = @new mysqli('127.0.0.1', 'root', '');
    if ($mysqli->connect_error) {
        $dbError = $mysqli->connect_error;
    } else {
        $dbConnected = true;
        $dbVersion = $mysqli->server_info;
        $res = $mysqli->query("SHOW DATABASES");
        if ($res) {
            while ($row = $res->fetch_array()) {
                $dbName = $row[0];
                if (!in_array($dbName, ['information_schema', 'performance_schema', 'mysql', 'sys'])) {
                    $databases[] = $dbName;
                }
            }
        }
        $mysqli->close();
    }
} catch (Throwable $e) {
    $dbError = $e->getMessage();
}

// Scan projects in DocumentRoot
$projects = [];
if (is_dir($docRoot)) {
    $items = scandir($docRoot);
    foreach ($items as $item) {
        if ($item === '.' || $item === '..' || $item[0] === '.') continue;
        $fullPath = $docRoot . '/' . $item;
        if (is_dir($fullPath)) {
            $projects[] = [
                'name' => $item,
                'path' => '/' . $item . '/',
                'mtime' => filemtime($fullPath)
            ];
        }
    }
}

// Important extensions check
$keyExtensions = [
    'mysqli' => extension_loaded('mysqli'),
    'pdo_mysql' => extension_loaded('pdo_mysql'),
    'curl' => extension_loaded('curl'),
    'gd' => extension_loaded('gd'),
    'zip' => extension_loaded('zip'),
    'bz2' => extension_loaded('bz2'),
    'iconv' => extension_loaded('iconv'),
    'mbstring' => extension_loaded('mbstring'),
    'openssl' => extension_loaded('openssl'),
    'opcache' => extension_loaded('Zend OPcache')
];

$memoryLimit = ini_get('memory_limit');
$uploadMax = ini_get('upload_max_filesize');
$postMax = ini_get('post_max_size');
$maxExec = ini_get('max_execution_time');
?>
<!DOCTYPE html>
<html lang="id">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>Localhost &bull; Dev Environment</title>
    <style>
        :root {
            --bg-base: #090d16;
            --bg-surface: #0f172a;
            --bg-card: #141e33;
            --bg-card-hover: #19253f;
            --bg-code: #0b1120;
            --border-subtle: rgba(255, 255, 255, 0.08);
            --border-highlight: rgba(255, 255, 255, 0.16);
            --text-primary: #f1f5f9;
            --text-secondary: #94a3b8;
            --text-muted: #64748b;
            --color-accent: #38bdf8;
            --color-emerald: #10b981;
            --color-emerald-bg: rgba(16, 185, 129, 0.12);
            --color-amber: #f59e0b;
            --color-amber-bg: rgba(245, 158, 11, 0.12);
            --color-rose: #f43f5e;
            --color-rose-bg: rgba(244, 63, 94, 0.12);
            --radius-md: 10px;
            --radius-lg: 14px;
            --font-sans: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif;
            --font-mono: ui-monospace, "SF Mono", "Cascadia Code", "JetBrains Mono", Consolas, monospace;
        }

        * {
            box-sizing: border-box;
            margin: 0;
            padding: 0;
        }

        body {
            background-color: var(--bg-base);
            color: var(--text-primary);
            font-family: var(--font-sans);
            line-height: 1.5;
            -webkit-font-smoothing: antialiased;
            min-height: 100vh;
            padding: 32px 20px 48px;
            background-image: 
                radial-gradient(circle at 10% 20%, rgba(56, 189, 248, 0.04) 0%, transparent 40%),
                radial-gradient(circle at 90% 80%, rgba(16, 185, 129, 0.04) 0%, transparent 40%);
        }

        .container {
            max-width: 1040px;
            margin: 0 auto;
        }

        /* Header */
        header {
            display: flex;
            align-items: center;
            justify-content: space-between;
            flex-wrap: wrap;
            gap: 16px;
            padding-bottom: 24px;
            border-bottom: 1px solid var(--border-subtle);
            margin-bottom: 28px;
        }

        .brand {
            display: flex;
            align-items: center;
            gap: 14px;
        }

        .brand-icon {
            width: 42px;
            height: 42px;
            border-radius: var(--radius-md);
            background: linear-gradient(135deg, #1e293b, #0f172a);
            border: 1px solid var(--border-highlight);
            display: flex;
            align-items: center;
            justify-content: center;
            color: var(--color-accent);
        }

        .brand-title {
            font-size: 1.25rem;
            font-weight: 700;
            letter-spacing: -0.02em;
            color: var(--text-primary);
        }

        .brand-sub {
            font-size: 0.825rem;
            color: var(--text-muted);
            font-family: var(--font-mono);
        }

        .header-actions {
            display: flex;
            align-items: center;
            gap: 10px;
        }

        .btn {
            display: inline-flex;
            align-items: center;
            gap: 8px;
            padding: 8px 16px;
            font-size: 0.85rem;
            font-weight: 600;
            border-radius: 8px;
            text-decoration: none;
            cursor: pointer;
            transition: all 0.15s ease;
            border: 1px solid transparent;
        }

        .btn-primary {
            background: #0284c7;
            color: #ffffff;
            border-color: #0369a1;
        }

        .btn-primary:hover {
            background: #0369a1;
        }

        .btn-secondary {
            background: var(--bg-surface);
            color: var(--text-secondary);
            border-color: var(--border-subtle);
        }

        .btn-secondary:hover {
            background: var(--bg-card);
            color: var(--text-primary);
            border-color: var(--border-highlight);
        }

        /* Status Badge */
        .status-pill {
            display: inline-flex;
            align-items: center;
            gap: 6px;
            padding: 3px 9px;
            border-radius: 9999px;
            font-size: 0.75rem;
            font-weight: 600;
            font-family: var(--font-mono);
        }

        .status-pill.online {
            background: var(--color-emerald-bg);
            color: var(--color-emerald);
            border: 1px solid rgba(16, 185, 129, 0.25);
        }

        .status-pill.offline {
            background: var(--color-rose-bg);
            color: var(--color-rose);
            border: 1px solid rgba(244, 63, 94, 0.25);
        }

        .pulse-dot {
            width: 7px;
            height: 7px;
            border-radius: 50%;
            background-color: currentColor;
            display: inline-block;
            box-shadow: 0 0 8px currentColor;
        }

        /* Grid */
        .section-label {
            font-size: 0.8rem;
            font-weight: 600;
            text-transform: uppercase;
            letter-spacing: 0.06em;
            color: var(--text-muted);
            margin-bottom: 12px;
            display: flex;
            align-items: center;
            gap: 8px;
        }

        .grid-services {
            display: grid;
            grid-template-columns: repeat(auto-fit, minmax(235px, 1fr));
            gap: 16px;
            margin-bottom: 28px;
        }

        .card {
            background: var(--bg-surface);
            border: 1px solid var(--border-subtle);
            border-radius: var(--radius-lg);
            padding: 18px 20px;
            transition: border-color 0.15s ease, background-color 0.15s ease;
        }

        .card:hover {
            border-color: var(--border-highlight);
            background: var(--bg-card);
        }

        .card-top {
            display: flex;
            align-items: center;
            justify-content: space-between;
            margin-bottom: 14px;
        }

        .card-service-info {
            display: flex;
            align-items: center;
            gap: 10px;
        }

        .service-icon {
            width: 32px;
            height: 32px;
            border-radius: 8px;
            background: var(--bg-card);
            border: 1px solid var(--border-subtle);
            display: flex;
            align-items: center;
            justify-content: center;
            color: var(--color-accent);
        }

        .service-name {
            font-size: 0.95rem;
            font-weight: 600;
            color: var(--text-primary);
        }

        .card-meta-list {
            list-style: none;
            display: flex;
            flex-direction: column;
            gap: 8px;
            font-size: 0.825rem;
        }

        .card-meta-item {
            display: flex;
            justify-content: space-between;
            align-items: center;
            color: var(--text-secondary);
        }

        .meta-val {
            font-family: var(--font-mono);
            color: var(--text-primary);
            font-weight: 500;
            background: var(--bg-code);
            padding: 2px 6px;
            border-radius: 4px;
            border: 1px solid var(--border-subtle);
            font-size: 0.78rem;
        }

        /* Two Column Layout */
        .layout-cols {
            display: grid;
            grid-template-columns: 1fr 1fr;
            gap: 20px;
            margin-bottom: 28px;
        }

        @media (max-width: 820px) {
            .layout-cols {
                grid-template-columns: 1fr;
            }
        }

        /* Projects Section */
        .project-list {
            display: flex;
            flex-direction: column;
            gap: 10px;
        }

        .project-item {
            display: flex;
            align-items: center;
            justify-content: space-between;
            padding: 12px 16px;
            background: var(--bg-surface);
            border: 1px solid var(--border-subtle);
            border-radius: var(--radius-md);
            text-decoration: none;
            transition: all 0.15s ease;
        }

        .project-item:hover {
            border-color: var(--color-accent);
            background: var(--bg-card);
            transform: translateX(3px);
        }

        .project-left {
            display: flex;
            align-items: center;
            gap: 12px;
        }

        .project-icon {
            color: var(--color-accent);
        }

        .project-title {
            font-size: 0.9rem;
            font-weight: 600;
            color: var(--text-primary);
        }

        .project-date {
            font-size: 0.75rem;
            color: var(--text-muted);
            font-family: var(--font-mono);
        }

        .project-link-icon {
            color: var(--text-muted);
        }

        .empty-state {
            padding: 24px;
            text-align: center;
            background: var(--bg-surface);
            border: 1px dashed var(--border-subtle);
            border-radius: var(--radius-md);
            color: var(--text-muted);
            font-size: 0.85rem;
        }

        /* Code / Snippet Box */
        .snippet-card {
            background: var(--bg-surface);
            border: 1px solid var(--border-subtle);
            border-radius: var(--radius-lg);
            padding: 20px;
        }

        .tabs-header {
            display: flex;
            gap: 8px;
            margin-bottom: 12px;
            border-bottom: 1px solid var(--border-subtle);
            padding-bottom: 8px;
        }

        .tab-btn {
            background: none;
            border: none;
            color: var(--text-secondary);
            font-size: 0.8rem;
            font-weight: 600;
            cursor: pointer;
            padding: 4px 10px;
            border-radius: 6px;
            font-family: var(--font-mono);
            transition: 0.15s ease;
        }

        .tab-btn.active {
            background: var(--bg-card);
            color: var(--color-accent);
        }

        .snippet-content {
            position: relative;
        }

        pre.code-box {
            background: var(--bg-code);
            border: 1px solid var(--border-subtle);
            border-radius: var(--radius-md);
            padding: 14px;
            font-family: var(--font-mono);
            font-size: 0.8rem;
            color: #cbd5e1;
            overflow-x: auto;
            line-height: 1.6;
        }

        .copy-btn {
            position: absolute;
            top: 8px;
            right: 8px;
            background: var(--bg-surface);
            border: 1px solid var(--border-subtle);
            color: var(--text-secondary);
            padding: 5px 10px;
            border-radius: 6px;
            font-size: 0.72rem;
            cursor: pointer;
            font-family: var(--font-mono);
            transition: all 0.15s ease;
        }

        .copy-btn:hover {
            color: var(--text-primary);
            border-color: var(--border-highlight);
        }

        /* Extensions Pills */
        .ext-grid {
            display: flex;
            flex-wrap: wrap;
            gap: 8px;
            margin-top: 14px;
        }

        .ext-pill {
            display: inline-flex;
            align-items: center;
            gap: 6px;
            padding: 4px 10px;
            background: var(--bg-surface);
            border: 1px solid var(--border-subtle);
            border-radius: 6px;
            font-size: 0.75rem;
            font-family: var(--font-mono);
            color: var(--text-secondary);
        }

        .ext-pill.loaded {
            color: var(--text-primary);
        }

        .ext-pill.loaded svg {
            color: var(--color-emerald);
        }

        .ext-pill.missing svg {
            color: var(--color-rose);
        }

        /* Database list badge */
        .db-tag-list {
            display: flex;
            flex-wrap: wrap;
            gap: 6px;
            margin-top: 8px;
        }

        .db-tag {
            font-size: 0.72rem;
            font-family: var(--font-mono);
            background: var(--bg-card);
            border: 1px solid var(--border-subtle);
            color: var(--text-secondary);
            padding: 2px 7px;
            border-radius: 4px;
        }

        /* Footer */
        footer {
            margin-top: 36px;
            padding-top: 20px;
            border-top: 1px solid var(--border-subtle);
            display: flex;
            justify-content: space-between;
            align-items: center;
            flex-wrap: wrap;
            gap: 12px;
            font-size: 0.78rem;
            color: var(--text-muted);
        }

        .footer-links {
            display: flex;
            gap: 16px;
        }

        .footer-link {
            color: var(--text-secondary);
            text-decoration: none;
            transition: color 0.15s;
        }

        .footer-link:hover {
            color: var(--color-accent);
        }
    </style>
</head>
<body>

<div class="container">
    <!-- Header -->
    <header>
        <div class="brand">
            <div class="brand-icon">
                <svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
                    <rect x="2" y="2" width="20" height="8" rx="2" ry="2"></rect>
                    <rect x="2" y="14" width="20" height="8" rx="2" ry="2"></rect>
                    <line x1="6" y1="6" x2="6.01" y2="6"></line>
                    <line x1="6" y1="18" x2="6.01" y2="18"></line>
                </svg>
            </div>
            <div>
                <h1 class="brand-title">Localhost Environment</h1>
                <div class="brand-sub">Root: <?= htmlspecialchars($docRoot) ?></div>
            </div>
        </div>

        <div class="header-actions">
            <a href="?action=phpinfo" target="_blank" class="btn btn-secondary">
                <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
                    <circle cx="12" cy="12" r="10"></circle>
                    <line x1="12" y1="16" x2="12" y2="12"></line>
                    <line x1="12" y1="8" x2="12.01" y2="8"></line>
                </svg>
                phpinfo()
            </a>
            <a href="/phpmyadmin/" target="_blank" class="btn btn-primary">
                <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
                    <ellipse cx="12" cy="5" rx="9" ry="3"></ellipse>
                    <path d="M21 12c0 1.66-4 3-9 3s-9-1.34-9-3"></path>
                    <path d="M3 5v14c0 1.66 4 3 9 3s9-1.34 9-3V5"></path>
                </svg>
                Buka phpMyAdmin
            </a>
        </div>
    </header>

    <!-- Services Overview -->
    <div class="section-label">
        <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
            <polyline points="22 12 18 12 15 21 9 3 6 12 2 12"></polyline>
        </svg>
        Layanan Server
    </div>

    <div class="grid-services">
        <!-- Apache -->
        <div class="card">
            <div class="card-top">
                <div class="card-service-info">
                    <div class="service-icon">
                        <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
                            <circle cx="12" cy="12" r="10"></circle>
                            <line x1="2" y1="12" x2="22" y2="12"></line>
                            <path d="M12 2a15.3 15.3 0 0 1 4 10 15.3 15.3 0 0 1-4 10 15.3 15.3 0 0 1-4-10 15.3 15.3 0 0 1 4-10z"></path>
                        </svg>
                    </div>
                    <div class="service-name">Apache HTTPD</div>
                </div>
                <span class="status-pill online"><span class="pulse-dot"></span> 80</span>
            </div>
            <ul class="card-meta-list">
                <li class="card-meta-item">
                    <span>Versi</span>
                    <span class="meta-val"><?= htmlspecialchars(explode(' ', $serverSoftware)[0]) ?></span>
                </li>
                <li class="card-meta-item">
                    <span>Host</span>
                    <span class="meta-val">localhost</span>
                </li>
                <li class="card-meta-item">
                    <span>Handler</span>
                    <span class="meta-val">proxy_fcgi</span>
                </li>
            </ul>
        </div>

        <!-- PHP Engine -->
        <div class="card">
            <div class="card-top">
                <div class="card-service-info">
                    <div class="service-icon">
                        <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
                            <polyline points="16 18 22 12 16 6"></polyline>
                            <polyline points="8 6 2 12 8 18"></polyline>
                        </svg>
                    </div>
                    <div class="service-name">PHP <?= htmlspecialchars($phpVersion) ?></div>
                </div>
                <span class="status-pill online"><span class="pulse-dot"></span> <?= htmlspecialchars($phpSapi) ?></span>
            </div>
            <ul class="card-meta-list">
                <li class="card-meta-item">
                    <span>Memory Limit</span>
                    <span class="meta-val"><?= htmlspecialchars($memoryLimit) ?></span>
                </li>
                <li class="card-meta-item">
                    <span>Upload Max</span>
                    <span class="meta-val"><?= htmlspecialchars($uploadMax) ?></span>
                </li>
                <li class="card-meta-item">
                    <span>Max Exec Time</span>
                    <span class="meta-val"><?= htmlspecialchars($maxExec) ?>s</span>
                </li>
            </ul>
        </div>

        <!-- MariaDB -->
        <div class="card">
            <div class="card-top">
                <div class="card-service-info">
                    <div class="service-icon">
                        <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
                            <ellipse cx="12" cy="5" rx="9" ry="3"></ellipse>
                            <path d="M21 12c0 1.66-4 3-9 3s-9-1.34-9-3"></path>
                            <path d="M3 5v14c0 1.66 4 3 9 3s9-1.34 9-3V5"></path>
                        </svg>
                    </div>
                    <div class="service-name">MariaDB</div>
                </div>
                <?php if ($dbConnected): ?>
                    <span class="status-pill online"><span class="pulse-dot"></span> 3306</span>
                <?php else: ?>
                    <span class="status-pill offline"><span class="pulse-dot"></span> Mati</span>
                <?php endif; ?>
            </div>
            <ul class="card-meta-list">
                <li class="card-meta-item">
                    <span>Status</span>
                    <span class="meta-val"><?= $dbConnected ? 'Terhubung' : 'Gagal' ?></span>
                </li>
                <li class="card-meta-item">
                    <span>User / Sandi</span>
                    <span class="meta-val">root / (kosong)</span>
                </li>
                <li class="card-meta-item">
                    <span>Databases</span>
                    <span class="meta-val"><?= count($databases) ?> db</span>
                </li>
            </ul>
        </div>

        <!-- phpMyAdmin -->
        <div class="card">
            <div class="card-top">
                <div class="card-service-info">
                    <div class="service-icon">
                        <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
                            <rect x="3" y="3" width="18" height="18" rx="2" ry="2"></rect>
                            <line x1="3" y1="9" x2="21" y2="9"></line>
                            <line x1="9" y1="21" x2="9" y2="9"></line>
                        </svg>
                    </div>
                    <div class="service-name">phpMyAdmin</div>
                </div>
                <span class="status-pill online"><span class="pulse-dot"></span> Siap</span>
            </div>
            <ul class="card-meta-list">
                <li class="card-meta-item">
                    <span>Auth Mode</span>
                    <span class="meta-val">cookie (auto root)</span>
                </li>
                <li class="card-meta-item">
                    <span>Route</span>
                    <span class="meta-val">/phpmyadmin/</span>
                </li>
                <li class="card-meta-item">
                    <span>Tautan</span>
                    <a href="/phpmyadmin/" target="_blank" style="color: var(--color-accent); text-decoration: none; font-size: 0.78rem; font-family: var(--font-mono);">Buka Panel &rarr;</a>
                </li>
            </ul>
        </div>
    </div>

    <!-- Main 2-Column Section -->
    <div class="layout-cols">
        <!-- Projects in /srv/http -->
        <div>
            <div class="section-label">
                <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
                    <path d="M22 19a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h5l2 3h9a2 2 0 0 1 2 2z"></path>
                </svg>
                Proyek di /srv/http
            </div>

            <div class="project-list">
                <!-- phpMyAdmin link item -->
                <a href="/phpmyadmin/" class="project-item" target="_blank">
                    <div class="project-left">
                        <div class="project-icon">
                            <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
                                <rect x="3" y="3" width="18" height="18" rx="2" ry="2"></rect>
                                <line x1="3" y1="9" x2="21" y2="9"></line>
                                <line x1="9" y1="21" x2="9" y2="9"></line>
                            </svg>
                        </div>
                        <div>
                            <div class="project-title">phpMyAdmin</div>
                            <div class="project-date">Database GUI Management</div>
                        </div>
                    </div>
                    <div class="project-link-icon">
                        <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
                            <line x1="7" y1="17" x2="17" y2="7"></line>
                            <polyline points="7 7 17 7 17 17"></polyline>
                        </svg>
                    </div>
                </a>

                <?php if (!empty($projects)): ?>
                    <?php foreach ($projects as $proj): ?>
                        <a href="<?= htmlspecialchars($proj['path']) ?>" class="project-item">
                            <div class="project-left">
                                <div class="project-icon">
                                    <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
                                        <path d="M22 19a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h5l2 3h9a2 2 0 0 1 2 2z"></path>
                                    </svg>
                                </div>
                                <div>
                                    <div class="project-title"><?= htmlspecialchars($proj['name']) ?></div>
                                    <div class="project-date">Diperbarui <?= date('d M Y, H:i', $proj['mtime']) ?></div>
                                </div>
                            </div>
                            <div class="project-link-icon">
                                <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
                                    <line x1="7" y1="17" x2="17" y2="7"></line>
                                    <polyline points="7 7 17 7 17 17"></polyline>
                                </svg>
                            </div>
                        </a>
                    <?php endforeach; ?>
                <?php else: ?>
                    <div class="empty-state">
                        Belum ada folder project lain di <code>/srv/http/</code>.<br>
                        Buat subfolder baru untuk langsung mengaksesnya lewat browser.
                    </div>
                <?php endif; ?>
            </div>

            <!-- Active Database Badges -->
            <?php if (!empty($databases)): ?>
                <div style="margin-top: 18px;">
                    <div class="section-label" style="margin-bottom: 6px;">
                        <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
                            <ellipse cx="12" cy="5" rx="9" ry="3"></ellipse>
                            <path d="M21 12c0 1.66-4 3-9 3s-9-1.34-9-3"></path>
                            <path d="M3 5v14c0 1.66 4 3 9 3s9-1.34 9-3V5"></path>
                        </svg>
                        Database Tersedia (<?= count($databases) ?>)
                    </div>
                    <div class="db-tag-list">
                        <?php foreach ($databases as $db): ?>
                            <span class="db-tag"><?= htmlspecialchars($db) ?></span>
                        <?php endforeach; ?>
                    </div>
                </div>
            <?php endif; ?>
        </div>

        <!-- Connection Snippets & Quick Reference -->
        <div>
            <div class="section-label">
                <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
                    <polyline points="4 17 10 11 4 5"></polyline>
                    <line x1="12" y1="19" x2="20" y2="19"></line>
                </svg>
                Snippet Koneksi & CLI
            </div>

            <div class="snippet-card">
                <div class="tabs-header">
                    <button class="tab-btn active" onclick="switchTab('env', this)">.env</button>
                    <button class="tab-btn" onclick="switchTab('pdo', this)">PHP PDO</button>
                    <button class="tab-btn" onclick="switchTab('cli', this)">CLI lamp</button>
                </div>

                <div class="snippet-content">
                    <!-- .env -->
                    <div id="tab-env" class="tab-pane">
                        <button class="copy-btn" onclick="copySnippet('code-env', this)">Salin</button>
                        <pre class="code-box" id="code-env">DB_CONNECTION=mysql
DB_HOST=127.0.0.1
DB_PORT=3306
DB_DATABASE=nama_database
DB_USERNAME=root
DB_PASSWORD=</pre>
                    </div>

                    <!-- PDO -->
                    <div id="tab-pdo" class="tab-pane" style="display: none;">
                        <button class="copy-btn" onclick="copySnippet('code-pdo', this)">Salin</button>
                        <pre class="code-box" id="code-pdo">$pdo = new PDO(
    'mysql:host=127.0.0.1;dbname=nama_database;charset=utf8mb4',
    'root',
    '',
    [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]
);</pre>
                    </div>

                    <!-- CLI lamp -->
                    <div id="tab-cli" class="tab-pane" style="display: none;">
                        <button class="copy-btn" onclick="copySnippet('code-cli', this)">Salin</button>
                        <pre class="code-box" id="code-cli">lamp status     # Cek status Apache, PHP-FPM, MariaDB
lamp restart    # Restart seluruh stack
lamp stop       # Hentikan semua service</pre>
                    </div>
                </div>

                <!-- PHP Extensions Status -->
                <div style="margin-top: 18px;">
                    <div style="font-size: 0.78rem; font-weight: 600; color: var(--text-muted); margin-bottom: 6px;">
                        Ekstensi PHP Aktif
                    </div>
                    <div class="ext-grid">
                        <?php foreach ($keyExtensions as $ext => $loaded): ?>
                            <div class="ext-pill <?= $loaded ? 'loaded' : 'missing' ?>">
                                <?php if ($loaded): ?>
                                    <svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round">
                                        <polyline points="20 6 9 17 4 12"></polyline>
                                    </svg>
                                <?php else: ?>
                                    <svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round">
                                        <line x1="18" y1="6" x2="6" y2="18"></line>
                                        <line x1="6" y1="6" x2="18" y2="18"></line>
                                    </svg>
                                <?php endif; ?>
                                <?= htmlspecialchars($ext) ?>
                            </div>
                        <?php endforeach; ?>
                    </div>
                </div>
            </div>
        </div>
    </div>

    <!-- Footer -->
    <footer>
        <div>
            Lingkungan Pengembangan Lokal &bull; CachyOS Linux
        </div>
        <div class="footer-links">
            <a href="http://localhost/phpmyadmin/" target="_blank" class="footer-link">phpMyAdmin</a>
            <a href="?action=phpinfo" target="_blank" class="footer-link">PHP Configuration</a>
        </div>
    </footer>
</div>

<script>
function switchTab(tabId, el) {
    document.querySelectorAll('.tab-btn').forEach(btn => btn.classList.remove('active'));
    document.querySelectorAll('.tab-pane').forEach(pane => pane.style.display = 'none');
    
    el.classList.add('active');
    const target = document.getElementById('tab-' + tabId);
    if (target) {
        target.style.display = 'block';
    }
}

function copySnippet(elementId, btn) {
    const text = document.getElementById(elementId).innerText;
    navigator.clipboard.writeText(text).then(() => {
        const orig = btn.innerText;
        btn.innerText = 'Tersalin';
        btn.style.borderColor = 'var(--color-emerald)';
        btn.style.color = 'var(--color-emerald)';
        setTimeout(() => {
            btn.innerText = orig;
            btn.style.borderColor = '';
            btn.style.color = '';
        }, 1800);
    }).catch(err => {
        console.error('Failed to copy', err);
    });
}
</script>

</body>
</html>

CFG_INDEX
TARGET_USER="${SUDO_USER:-$USER}"
chown -R "$TARGET_USER":http /srv/http
chmod -R 775 /srv/http

systemctl enable httpd.service
systemctl restart httpd.service

echo ""
echo "=========================================================="
echo "✅ INSTALASI & KONFIGURASI BERHASIL!"
echo "=========================================================="
echo "🌐 Web Server        : http://localhost"
echo "🗄️  phpMyAdmin       : http://localhost/phpmyadmin"
echo "👤 Username          : root"
echo "🔑 Password          : (dikosongkan / tanpa password)"
echo "📁 Document Root     : /srv/http"
echo "=========================================================="
