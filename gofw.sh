#!/usr/bin/env bash
# Emergency SSH recovery for AlmaLinux KVM/Virtualizor hosts.
# Stops/removes host security packages, but DOES NOT flush FORWARD/NAT/nft rules.
set -u

if [ "${EUID:-$(id -u)}" -ne 0 ]; then
  echo "ERROR: run as root"
  exit 1
fi

TS="$(date +%Y%m%d-%H%M%S)"
BK="/root/firewall-backup-$TS"
mkdir -p "$BK"

echo "[1/6] Backing up firewall state to $BK"
command -v iptables-save >/dev/null 2>&1 && iptables-save > "$BK/iptables.rules" 2>/dev/null || true
command -v ip6tables-save >/dev/null 2>&1 && ip6tables-save > "$BK/ip6tables.rules" 2>/dev/null || true
command -v nft >/dev/null 2>&1 && nft list ruleset > "$BK/nftables.rules" 2>/dev/null || true
command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --list-all-zones > "$BK/firewalld-zones.txt" 2>/dev/null || true

echo "[2/6] Stopping and disabling Fail2ban, CrowdSec, bouncers, firewalld"
for svc in fail2ban crowdsec crowdsec-firewall-bouncer crowdsec-firewall-bouncer-iptables crowdsec-firewall-bouncer-nftables firewalld; do
  systemctl disable --now "$svc" >/dev/null 2>&1 || true
done

echo "[3/6] Removing installed Fail2ban/CrowdSec/firewalld packages"
mapfile -t PKGS < <(rpm -qa | grep -Ei '^(firewalld|fail2ban|crowdsec)' || true)
if [ "${#PKGS[@]}" -gt 0 ]; then
  printf 'Removing: %s\n' "${PKGS[*]}"
  dnf remove -y "${PKGS[@]}" || echo "WARNING: Some packages could not be removed"
else
  echo "No matching packages installed"
fi

echo "[4/6] Opening host INPUT policy only (preserving FORWARD and NAT)"
if command -v iptables >/dev/null 2>&1; then
  iptables -P INPUT ACCEPT 2>/dev/null || true
  iptables -I INPUT 1 -p tcp --dport 18036 -j ACCEPT 2>/dev/null || true
  iptables -I INPUT 1 -p tcp --dport 22 -j ACCEPT 2>/dev/null || true
fi
if command -v ip6tables >/dev/null 2>&1; then
  ip6tables -P INPUT ACCEPT 2>/dev/null || true
  ip6tables -I INPUT 1 -p tcp --dport 18036 -j ACCEPT 2>/dev/null || true
  ip6tables -I INPUT 1 -p tcp --dport 22 -j ACCEPT 2>/dev/null || true
fi

echo "[5/6] Starting SSH"
systemctl enable --now sshd || true

echo "[6/6] Diagnostics"
echo "--- SSH effective ports/listeners ---"
sshd -T 2>/dev/null | grep '^port' || true
ss -lntp 2>/dev/null | grep sshd || true
echo "--- Host addresses (VIF omitted) ---"
ip -br addr 2>/dev/null | grep -v '^vif' || true
echo "--- Routes ---"
ip route 2>/dev/null || true
echo "--- Gateway test ---"
GW="$(ip route show default 2>/dev/null | awk 'NR==1{print $3}')"
[ -n "$GW" ] && ping -c 3 -W 2 "$GW" || echo "WARNING: no default gateway found"
echo "--- Remaining packages ---"
rpm -qa | grep -Ei '^(firewalld|fail2ban|crowdsec)' || echo "No matching firewall/security packages remain"

echo
echo "DONE. Backup: $BK"
echo "IMPORTANT: FORWARD/NAT/nft rules were not flushed to protect VPS networking."
