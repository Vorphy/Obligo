#!/usr/bin/env bash
# Publikacja kalkulatora na wspólnym serwerze Oracle (https://obligo.aitypuje.pl). Można powtarzać. Z laptopa (Git Bash;
# adres serwera celowo nie jest tu zapisany, bo to repozytorium jest publiczne):
#   ssh <serwer> 'sudo bash -s' < serwer/instaluj.sh
#
# Serwer co 15 min pobiera repozytorium z GitHuba i wystawia tylko pliki strony. Dane o obligacjach nadal aktualizuje
# GitHub Actions (update-data.yml), więc nowa oferta trafia na stronę sama. nginx słucha lokalnie (127.0.0.1:8083),
# z internetu wchodzi się przez tunel Cloudflare "oracle-tennis".
set -euo pipefail

id obligo >/dev/null 2>&1 || adduser --system --group --home /var/lib/obligo --shell /usr/sbin/nologin obligo
install -d -o obligo -g obligo -m 755 /var/lib/obligo /var/www/obligo

cat > /usr/local/bin/obligo-publikuj <<'SH'
#!/usr/bin/env bash
# Pobiera repozytorium i podmienia pliki strony, gdy się zmieniły. Uruchamia obligo.timer jako użytkownik obligo.
set -euo pipefail
R=/var/lib/obligo/repo; W=/var/www/obligo
[ -d $R/.git ] || git clone -q --depth 1 https://github.com/Vorphy/Obligo.git $R
cd $R
git fetch -q --depth 1 origin main && git reset -q --hard origin/main
python3 -c "import json; assert json.load(open('data.json'))['bonds']"   # uszkodzonych danych nie publikujemy
# Numer wersji (skrót treści) w adresach skryptów: po zmianie pliku przeglądarka musi pobrać nowy, zamiast brać z pamięci.
for f in engine.js data.js; do
  sed -i "s#src=\"$f\"#src=\"$f?v=$(sha256sum $f | cut -c1-10)\"#" index.html
  grep -q "src=\"$f?v=" index.html || { echo "BŁĄD: w index.html nie ma skryptu $f"; exit 1; }
done
for f in engine.js data.js data.json index.html; do   # index.html na końcu: wskazuje na pliki, które już są
  [ -s $f ] || { echo "BŁĄD: brak $f"; exit 1; }
  cmp -s $f $W/$f || { install -m 644 $f $W/.$f.nowy && mv -f $W/.$f.nowy $W/$f; echo "zaktualizowano $f ($(git rev-parse --short HEAD))"; }
done
SH
chmod 755 /usr/local/bin/obligo-publikuj

cat > /etc/systemd/system/obligo.service <<'UNIT'
[Unit]
Description=Obligo - pobranie strony z GitHuba
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
User=obligo
ExecStart=/usr/local/bin/obligo-publikuj
TimeoutStartSec=5min
NoNewPrivileges=true
ProtectSystem=strict
ReadWritePaths=/var/lib/obligo /var/www/obligo
ProtectHome=true
PrivateTmp=true
UNIT
cat > /etc/systemd/system/obligo.timer <<'UNIT'
[Unit]
Description=Obligo - pobranie strony z GitHuba co 15 min

[Timer]
OnCalendar=*:07/15
RandomizedDelaySec=60

[Install]
WantedBy=timers.target
UNIT

cat > /etc/nginx/sites-available/obligo <<'NGINX'
# Kalkulator obligacji (pliki statyczne). Tylko lokalnie, z internetu przez tunel Cloudflare "oracle-tennis".
server {
    listen 127.0.0.1:8083;
    server_name obligo.aitypuje.pl;
    root /var/www/obligo;
    index index.html;
    access_log /var/log/nginx/obligo.log;   # osobno: build TenSamSkładu czyta wspólny access.log
    server_tokens off;
    charset utf-8;
    absolute_redirect off;

    gzip on;
    gzip_types text/css application/javascript application/json;

    # Przeglądarka pyta przy każdym wejściu, czy plik się zmienił: nowa oferta jest widoczna od razu. "private" jest
    # potrzebne, bo bez niego Cloudflare zapamiętuje pliki .js i zamienia nagłówek na 4 godziny.
    add_header Cache-Control "private, no-cache" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;

    location / { try_files $uri $uri/ =404; }
    location ~ /\. { return 404; }
}
NGINX
ln -sf /etc/nginx/sites-available/obligo /etc/nginx/sites-enabled/obligo

systemctl daemon-reload
systemctl start obligo.service
systemctl enable -q --now obligo.timer
# nginx jest wspólny z TenSamSkładem: przeładowanie tylko po udanym sprawdzeniu konfiguracji
if nginx -t -q; then systemctl reload nginx; else rm -f /etc/nginx/sites-enabled/obligo; echo "BŁĄD: konfiguracja nginx, cofnięte"; exit 1; fi
echo "Gotowe: $(ls /var/www/obligo | tr '\n' ' ')"
