#!/bin/sh
# Run as root inside the bundled PostgreSQL container.
set -eu
umask 077
ca=/run/geared-ca
trust=/run/geared-trust
server=/run/geared-tls
cert=$server/current/server.crt
root=$trust/ca.crt

issue() {
  chmod 0700 "$ca"
  chmod 0755 "$trust" "$server"
  if [ ! -s "$ca/ca.key" ]; then
    openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$ca/new.key"
    mv "$ca/new.key" "$ca/ca.key"
    rm -f "$root"
  fi
  if ! openssl x509 -in "$root" -checkend 31536000 -noout >/dev/null 2>&1; then
    openssl req -new -x509 -days 3650 -key "$ca/ca.key" -subj '/CN=Geared PostgreSQL CA' \
      -addext 'basicConstraints=critical,CA:TRUE,pathlen:0' \
      -addext 'keyUsage=critical,keyCertSign,cRLSign' -out "$trust/new.crt"
    chmod 0644 "$trust/new.crt"
    mv "$trust/new.crt" "$root"
  fi

  if [ -s "$server/current/server.key" ] &&
     openssl x509 -in "$cert" -checkend 2592000 -noout >/dev/null 2>&1 &&
     openssl verify -CAfile "$root" -verify_hostname db "$cert" >/dev/null 2>&1; then
    return
  fi

  # Switch the key and certificate together. Keep both directories on the same volume.
  next=a
  if [ "$(readlink "$server/current" || true)" = a ]; then next=b; fi
  dir=$server/$next
  mkdir -p "$dir"
  chmod 0755 "$dir"
  openssl req -new -x509 -days 90 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -noenc \
    -keyout "$dir/server.key" -out "$dir/server.crt" -subj '/CN=db' \
    -CA "$root" -CAkey "$ca/ca.key" -addext 'subjectAltName=DNS:db' \
    -addext 'basicConstraints=critical,CA:FALSE' -addext 'extendedKeyUsage=serverAuth'
  openssl verify -CAfile "$root" -verify_hostname db -purpose sslserver "$dir/server.crt"
  chown root:postgres "$dir/server.key"
  chmod 0640 "$dir/server.key"
  chmod 0644 "$dir/server.crt"
  ln -sfn "$next" "$server/new"
  mv -Tf "$server/new" "$server/current"
}

case "$1" in
  start)
    issue
    printf '%s\n' 'hostnossl all all all reject' 'hostnossl replication all all reject' \
      "include $PGDATA/pg_hba.conf" > "$server/pg_hba.conf"
    chmod 0644 "$server/pg_hba.conf"
    ;;
  check)
    pg_isready -q -h 127.0.0.1 -U geared || exit 1
    if [ ! -f "$server/checked" ] || [ -n "$(find "$server/checked" -mmin +1440)" ]; then
      issue
      expected=$(openssl x509 -in "$cert" -noout -fingerprint -sha256)
      served() {
        openssl s_client -starttls postgres -connect 127.0.0.1:5432 -servername db </dev/null 2>/dev/null |
          openssl x509 -noout -fingerprint -sha256
      }
      if [ "$(served)" != "$expected" ]; then
        gosu postgres pg_ctl -D "$PGDATA" reload
        sleep 1
        test "$(served)" = "$expected"
      fi
      touch "$server/checked"
    fi
    PGPASSWORD=$(cat "$POSTGRES_PASSWORD_FILE") PGHOSTADDR=127.0.0.1 \
      PGSSLMODE=verify-full PGSSLROOTCERT="$root" \
      psql -X -h db -U geared -d geared -Atqc 'SELECT 1' >/dev/null
    ;;
  *) exit 64 ;;
esac
