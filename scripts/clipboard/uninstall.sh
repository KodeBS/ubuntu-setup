#!/usr/bin/env bash
# Gỡ GNOME extension Clipboard Indicator + trả Super+V về cho message tray.
#
# Không gỡ wl-clipboard: nó là gói dùng chung (git.sh dùng để copy public key),
# và nằm ở module base.
#
# Chạy được cả ngoài session GNOME (SSH, TTY): xoá file không cần GNOME, còn
# gsettings chỉ cần D-Bus session của user — không có thì tự nối vào bus của
# user đang đăng nhập. Chỉ khi không có cả bus mới bỏ phần cấu hình, và nói rõ
# phải chạy lệnh nào để dọn nốt.
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"

require_ubuntu

UUID="${CLIPBOARD_EXT_UUID:-clipboard-indicator@tudmotu.com}"
EXT_DIR="$HOME/.local/share/gnome-shell/extensions/$UUID"
LEFT=0   # số thứ còn sót, để câu kết không nói "sạch" khi chưa sạch

# --- helper GVariant kiểu 'as' ---------------------------------------------------
gv_split() { grep -o "'[^']*'" <<<"${1:-}" | tr -d "'" || true; }
gv_pack() {
  local out="" x
  for x in "$@"; do out+="'${x}', "; done
  printf "[%s]" "${out%, }"
}

# --- 0. gsettings có dùng được không ----------------------------------------------
# Qua SSH/TTY thì không có DBUS_SESSION_BUS_ADDRESS, gsettings rơi về backend
# memory: lệnh set chạy "thành công" mà không ghi gì. Nối vào bus của user nếu có.
if [[ -z "${DBUS_SESSION_BUS_ADDRESS:-}" && -S "/run/user/$(id -u)/bus" ]]; then
  export DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$(id -u)/bus"
fi
can_gsettings() {
  has gsettings && [[ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]] &&
    gsettings get org.gnome.shell enabled-extensions >/dev/null 2>&1
}
GS=0
if can_gsettings; then
  GS=1
else
  warn "Không dùng được gsettings (không có GNOME/D-Bus session) — chỉ xoá file."
fi

# Bỏ $UUID khỏi một key kiểu 'as' của org.gnome.shell.
drop_from_list() { # drop_from_list <key>
  local key="$1" list keep=() p removed=0
  list="$(gsettings get org.gnome.shell "$key" 2>/dev/null || echo '@as []')"
  while IFS= read -r p; do
    [[ -z "$p" ]] && continue
    if [[ "$p" == "$UUID" ]]; then removed=1; else keep+=("$p"); fi
  done < <(gv_split "$list")

  if (( removed )); then
    gsettings set org.gnome.shell "$key" "$(gv_pack "${keep[@]+"${keep[@]}"}")"
    ok "Đã gỡ $UUID khỏi $key."
  else
    dim "$UUID không nằm trong $key."
  fi
}

# --- 1. tắt & gỡ extension --------------------------------------------------------
disable_extension() {
  (( GS )) || return 0
  has gnome-extensions && gnome-extensions disable "$UUID" >/dev/null 2>&1 || true
}

remove_extension() {
  if (( GS )) && has gnome-extensions; then
    if gnome-extensions uninstall "$UUID" >/dev/null 2>&1; then
      ok "Đã gỡ extension $UUID."
    else
      dim "GNOME không thấy extension $UUID."
    fi
  fi
  # uninstall qua shell có thể không xoá được (shell chưa quét thấy thư mục,
  # hoặc không có shell): xoá thẳng cho chắc.
  if [[ -d "$EXT_DIR" ]]; then
    safe_rm "$EXT_DIR" && ok "Đã xoá $EXT_DIR." || { warn "Không xoá được $EXT_DIR."; LEFT=$((LEFT + 1)); }
  fi
}

# `gnome-extensions disable` ghi UUID vào disabled-extensions — nên dọn cả hai
# danh sách, và dọn SAU khi disable/uninstall.
clean_lists() {
  (( GS )) || return 0
  drop_from_list enabled-extensions
  drop_from_list disabled-extensions
}

# --- 2. trả Super+V về message tray ----------------------------------------------
# install.sh đã gỡ <Super>v khỏi toggle-message-tray; reset để GNOME lấy lại
# giá trị mặc định của bản shell đang chạy.
restore_shortcut() {
  (( GS )) || return 0
  local cur
  cur="$(gsettings get org.gnome.shell.keybindings toggle-message-tray 2>/dev/null || echo '')"
  if [[ "$cur" == *"<Super>v"* ]]; then
    dim "toggle-message-tray vẫn đang giữ <Super>v, không cần đổi."
    return 0
  fi
  # Clipboard của KodeBS Homelab có thể đang được gán Super+V: trả phím cho
  # tray lúc đó là giành phím của nó.
  local kodebs="${XDG_CONFIG_HOME:-$HOME/.config}/kodebs-clipboard/config.json"
  if [[ -f "$kodebs" ]] && grep -q '<Super>v' "$kodebs"; then
    dim "Clipboard KodeBS đang dùng Super+V — giữ nguyên toggle-message-tray."
    return 0
  fi
  if gsettings reset org.gnome.shell.keybindings toggle-message-tray 2>/dev/null; then
    ok "Đã trả Super+V về cho message tray (mặc định GNOME)."
  else
    warn "Không reset được toggle-message-tray."
    LEFT=$((LEFT + 1))
  fi
}

disable_extension
remove_extension
clean_lists
restore_shortcut

# --- 3. lịch sử clipboard (chỉ khi --purge) ---------------------------------------
if purging; then
  if (( GS )) && has dconf; then
    dconf reset -f /org/gnome/shell/extensions/clipboard-indicator/ 2>/dev/null || true
  fi
  safe_rm "$HOME/.cache/clipboard-indicator@tudmotu.com" "$HOME/.cache/$UUID" \
    && ok "Đã xoá cấu hình + lịch sử clipboard." \
    || { warn "Còn sót cache clipboard."; LEFT=$((LEFT + 1)); }
else
  dim "Giữ lịch sử clipboard trong ~/.cache/$UUID (cài lại là còn nguyên)."
fi

# --- 4. kết ------------------------------------------------------------------------
if (( ! GS )); then
  warn "Chưa dọn phần cấu hình GNOME. Trong session GNOME, chạy lại module này, hoặc:"
  dim "  gsettings reset org.gnome.shell.keybindings toggle-message-tray"
  dim "  (và bỏ $UUID khỏi org.gnome.shell enabled-extensions / disabled-extensions)"
  LEFT=$((LEFT + 1))
fi
if (( LEFT )); then
  warn "Phần clipboard còn $LEFT mục chưa gỡ được (xem cảnh báo ở trên)."
else
  ok "Đã gỡ sạch phần clipboard. Logout/reboot để GNOME Shell nạp lại không có extension."
fi
