#!/usr/bin/env bash
# Conteo de conexiones SSH por cuenta:
#  - cuenta los procesos sshd / sshd-session del UID del usuario (las
#    apps VPN solo reenvían puertos: el título no lleva "usuario@", y en
#    OpenSSH >= 9.8 el proceso se llama sshd-session);
#  - los limitadores (legacy y framework) seleccionan por UID, no por la
#    columna user= de ps (que trunca nombres largos).
set -u
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=tests/unit/lib/menu-sandbox.sh
source "$ROOT/tests/unit/lib/menu-sandbox.sh"

printf '101 50 sshd\n102 40 sshd\n103 5 bash\n' > "$T/ps-ana"
printf '201 30 sshd-session\n' > "$T/ps-usuariolargo"
check "ssh: 2 conexiones sshd (sin '@' en el título)" bash -c "[[ \$(PATH='$T/bin':\$PATH bash -c 'source \"$MENU\" >/dev/null 2>&1; ssh_count_online ana') == 2 ]]"
check "ssh: sshd-session (OpenSSH >= 9.8) cuenta" bash -c "[[ \$(PATH='$T/bin':\$PATH bash -c 'source \"$MENU\" >/dev/null 2>&1; ssh_count_online usuariolargo') == 1 ]]"
check "ssh: sin procesos -> 0" bash -c "[[ \$(PATH='$T/bin':\$PATH bash -c 'source \"$MENU\" >/dev/null 2>&1; ssh_count_online nadie') == 0 ]]"
check "framework: mismo conteo en lib/account-display.sh" grep -qF "grep -cxE 'sshd|sshd-session'" "$ROOT/lib/account-display.sh"
for f in legacy/modules/56-proxies.sh modules/ssh.sh; do
  check "limitador por UID y sshd-session: $f" bash -c "grep -qF 'ps -o pid=,etimes=,comm= -u' '$ROOT/$f' && grep -qF '\"sshd-session\"' '$ROOT/$f' && ! grep -qF 'user=,comm=' '$ROOT/$f'"
done

# El limitador legacy mata la sesión más antigua cuando se pasa del límite.
mkdir -p "$T/lim"
awk "/^cat <<'SSHLimitChecker'/{f=1; next} /^SSHLimitChecker\$/{f=0} f" "$ROOT/legacy/modules/56-proxies.sh" \
  | sed -e "s#/etc/nexora-tunnel/#$T/lim/#g" -e "s#/run/lock/#$T/lock/#g" > "$T/limiter.sh"
printf 'ana\t1\n' > "$T/lim/ssh-limits.tsv"
cat > "$T/bin/kill" <<EOF2
#!/bin/bash
echo "kill \$*" >> "$LOG"
EOF2
chmod 755 "$T/bin/kill"
: > "$T/users"; echo ana >> "$T/users"
mkdir -p "$T/lock"
# kill es interno de bash: se desactiva para usar el simulado (nunca se
# envían señales reales desde la prueba).
PATH="$T/bin:$PATH" bash -c "enable -n kill; source '$T/limiter.sh'"
check "limitador: mata la más antigua (pid 101) y deja la nueva" bash -c "grep -qx 'kill -TERM 101' '$LOG' && ! grep -q 'kill -TERM 102' '$LOG'"

printf 'ssh online: %d/%d checks ok\n' "$((CHECKS - FAILURES))" "$CHECKS"
[[ "$FAILURES" -eq 0 ]]
