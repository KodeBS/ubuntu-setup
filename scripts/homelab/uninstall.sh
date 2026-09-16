#!/usr/bin/env bash
# Gỡ KodeBS Homelab + repo apt của KodeBS.
#
# Luôn gỡ 3 GNOME extension app đã cài (Clipboard, AI Usage, GitHub Work): mỗi cái
# mang helper riêng trong thư mục của nó, để lại thì chúng vẫn chạy trên top bar
# dù gói đã gỡ.
#
# MẶC ĐỊNH GIỮ dữ liệu: ~/.config/KodeBS Homelab (settings.json), lịch sử
# clipboard, cấu hình/cache của các extension. Cài lại là mọi thứ như cũ. Chỉ
# --purge mới xoá, và phải gõ 'yes'.
#
# Repo apt chỉ bị gỡ khi trên máy không còn gói KodeBS nào khác — gỡ 1 app mà
# cắt luôn đường update của các app còn lại thì quá tay.
#
# KHÔNG đụng tới những gì app đã cấu hình cho hệ thống: site Nginx, rule UFW,
# /etc/docker/daemon.json, xrdp. Đó là cấu hình server đang chạy, phải tự tay
# tháo trong app trước khi gỡ nếu muốn.
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"

KEYRING=/etc/apt/keyrings/kodebs.asc
SOURCES=/etc/apt/sources.list.d/kodebs.sources
PKG=kodebs-homelab

require_ubuntu
need_sudo

if pkg_installed "$PKG"; then
  apt_remove "$PKG"
else
  dim "$PKG chưa cài."
fi

# Entry autostart do chính app ghi vào ~/.config/autostart, dpkg không biết tới
# nó. Để lại thì mỗi lần đăng nhập desktop lại cố chạy một binary đã bị gỡ.
autostart="${XDG_CONFIG_HOME:-$HOME/.config}/autostart/kodebs-homelab.desktop"
if [[ -f "$autostart" ]]; then
  safe_rm "$autostart" && ok "Đã bỏ entry autostart." || warn "Không xoá được $autostart"
fi

# --- GNOME extensions app đã cài -------------------------------------------------
EXTENSIONS=(clipboard@kodebs.github.io ai-usage-indicator@kodebs.github.io github-work@kodebs.github.io)
EXT_ROOT="${XDG_DATA_HOME:-$HOME/.local/share}/gnome-shell/extensions"

# Qua SSH/TTY không có DBUS_SESSION_BUS_ADDRESS thì gsettings ghi vào backend
# memory — "thành công" mà không lưu gì. Nối vào bus của user nếu có.
if [[ -z "${DBUS_SESSION_BUS_ADDRESS:-}" && -S "/run/user/$(id -u)/bus" ]]; then
  export DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$(id -u)/bus"
fi
GS=0
if has gsettings && [[ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]] &&
  gsettings get org.gnome.shell enabled-extensions >/dev/null 2>&1; then
  GS=1
fi

gv_split() { grep -o "'[^']*'" <<<"${1:-}" | tr -d "'" || true; }
gv_pack() {
  local out="" x
  for x in "$@"; do out+="'${x}', "; done
  printf "[%s]" "${out%, }"
}

# Bỏ các extension của KodeBS khỏi một key kiểu 'as' của org.gnome.shell.
drop_extensions() { # drop_extensions <key>
  local key="$1" list keep=() p u gone=0
  list="$(gsettings get org.gnome.shell "$key" 2>/dev/null || echo '@as []')"
  while IFS= read -r p; do
    [[ -z "$p" ]] && continue
    for u in "${EXTENSIONS[@]}"; do [[ "$p" == "$u" ]] && { gone=1; continue 2; }; done
    keep+=("$p")
  done < <(gv_split "$list")
  if (( gone )); then
    gsettings set org.gnome.shell "$key" "$(gv_pack "${keep[@]+"${keep[@]}"}")"
    ok "Đã bỏ extension KodeBS khỏi $key."
  fi
}

if (( GS )); then
  # Tắt trước khi xoá thư mục, để shell dừng chúng thay vì chạy tiếp tới lúc logout.
  for u in "${EXTENSIONS[@]}"; do
    has gnome-extensions && gnome-extensions disable "$u" >/dev/null 2>&1 || true
  done
  # `gnome-extensions disable` ghi UUID vào disabled-extensions: dọn cả hai.
  drop_extensions enabled-extensions
  drop_extensions disabled-extensions
else
  warn "Không dùng được gsettings (không có GNOME/D-Bus session) — chỉ xoá thư mục extension."
  warn "Trong session GNOME, chạy lại module này để bỏ chúng khỏi enabled-extensions."
fi

for u in "${EXTENSIONS[@]}"; do
  if [[ -d "$EXT_ROOT/$u" ]]; then
    safe_rm "$EXT_ROOT/$u" && ok "Đã xoá extension $u." || warn "Không xoá được $EXT_ROOT/$u"
  fi
done

# --- repo apt --------------------------------------------------------------------
# Còn gói KodeBS nào khác thì giữ repo lại.
others="$(dpkg-query -W -f='${binary:Package} ${Status}\n' 'kodebs-*' 2>/dev/null \
  | awk '$2" "$3" "$4 == "install ok installed" { print $1 }' \
  | grep -vx "$PKG" || true)"

if [[ -n "$others" ]]; then
  warn "Giữ repo KodeBS: còn gói khác đang dùng nó ($(echo "$others" | tr '\n' ' '))."
elif [[ -f "$SOURCES" || -f "$KEYRING" ]]; then
  safe_rm "$SOURCES" "$KEYRING" \
    && ok "Đã gỡ repo apt KodeBS." \
    || warn "Không dọn sạch được repo KodeBS."
fi

# --- dữ liệu người dùng ------------------------------------------------------------
cfg="${XDG_CONFIG_HOME:-$HOME/.config}"
cache="${XDG_CACHE_HOME:-$HOME/.cache}"
share="${XDG_DATA_HOME:-$HOME/.local/share}"
state="${XDG_STATE_HOME:-$HOME/.local/state}"
DATA=(
  "$cfg/KodeBS Homelab"               # settings.json của app
  "$cache/kodebs-homelab"             # cache WebKit của app
  "$state/kodebs-homelab"             # startup.log
  "$share/kodebs-clipboard"           # lịch sử clipboard, cả ảnh
  "$cfg/kodebs-clipboard"
  "$cfg/ai-usage-indicator"
  "$cache/ai-usage-indicator"
  "$cfg/github-work"                  # state ẩn/đã xem + cấu hình
  "$cache/github-work"
)
present=()
for d in "${DATA[@]}"; do [[ -e "$d" ]] && present+=("$d"); done

if purging; then
  if (( ${#present[@]} )); then
    if confirm_danger "Sắp xoá thiết lập của app, lịch sử clipboard và dữ liệu extension:
$(printf '    %s\n' "${present[@]}")"; then
      safe_rm "${present[@]}" && ok "Đã xoá dữ liệu KodeBS Homelab." || warn "Còn sót dữ liệu."
      if (( GS )) && has dconf; then
        dconf reset -f /org/gnome/shell/extensions/kodebs-clipboard/ 2>/dev/null || true
      fi
    else
      dim "Giữ dữ liệu KodeBS Homelab."
    fi
  fi
else
  for d in "${present[@]+"${present[@]}"}"; do dim "Giữ \"$d\"."; done
fi

cat <<'EOF'

Script không tự tháo những thứ app đã đổi trên hệ thống (còn nguyên và vẫn chạy):
  • site Nginx trong /etc/nginx/sites-enabled
  • rule UFW / cấu hình xrdp của Direct Link
  • /etc/docker/daemon.json (bản cũ nằm ở daemon.json.kodebs.bak)
Muốn sạch hẳn thì tắt từng thứ trong app TRƯỚC khi gỡ.
EOF

ok "Xong phần homelab."
