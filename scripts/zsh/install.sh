#!/usr/bin/env bash
# zsh + Oh My Zsh + plugin (autosuggestions, syntax-highlighting) + Powerlevel10k.
# Ref: https://github.com/ohmyzsh/ohmyzsh#basic-installation
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"

require_ubuntu

# --- (tuỳ chọn) segment số PR GitHub trên prompt --------------------------------
# Hiện "#123" cạnh tên nhánh, nền xanh=OPEN / tím=MERGED / đỏ=CLOSED. Lấy từ
# `gh pr list` chạy nền, cache 3 phút ở ~/.cache/p10k-git-pr nên prompt vẫn nhanh.
# Cần gh (module git) đã `gh auth login`; chưa có gh thì segment tự ẩn, không lỗi.
# ZSH_GIT_PR=1/0 để bỏ qua phần hỏi. Cài thêm sau này: `./zsh/install.sh git-pr`.
install_git_pr_segment() {
  local want_git_pr
  case "${ZSH_GIT_PR:-ask}" in
    1) want_git_pr=1 ;;
    0) want_git_pr=0 ;;
    *) confirm "Hiện số PR GitHub cạnh tên nhánh trên prompt? (cần gh CLI)" \
         && want_git_pr=1 || want_git_pr=0 ;;
  esac
  if (( want_git_pr )); then
    GIT_PR_SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/p10k-git-pr.zsh"
    if [[ -f "$GIT_PR_SRC" ]]; then
      if [[ -f "$HOME/.p10k-git-pr.zsh" ]] && ! cmp -s "$GIT_PR_SRC" "$HOME/.p10k-git-pr.zsh"; then
        backup_file "$HOME/.p10k-git-pr.zsh"
      fi
      cp "$GIT_PR_SRC" "$HOME/.p10k-git-pr.zsh"
      # Phải nằm SAU dòng source ~/.p10k.zsh vì nó chèn vào POWERLEVEL9K_LEFT_PROMPT_ELEMENTS.
      ensure_line "$HOME/.zshrc" '[[ -f ~/.p10k-git-pr.zsh ]] && source ~/.p10k-git-pr.zsh'
      ok "Đã bật segment PR (~/.p10k-git-pr.zsh). Sau \`gh pr create\` gõ \`git-pr-refresh\` để cập nhật ngay."
      has gh || warn "Chưa có gh CLI -> segment sẽ ẩn cho tới khi cài (module git) và \`gh auth login\`."
    else
      warn "Không thấy $GIT_PR_SRC — bỏ qua segment PR."
    fi
  else
    dim "Bỏ qua segment PR (chạy lại với ZSH_GIT_PR=1 nếu muốn)."
  fi
}

# --- chỉ cài thêm segment số PR, không đụng phần còn lại ---------------------------
if [[ "${1:-}" == "git-pr" ]]; then
  [[ -f "$HOME/.p10k.zsh" ]] || warn "Chưa thấy ~/.p10k.zsh — segment chỉ hiện khi đang dùng Powerlevel10k."
  ZSH_GIT_PR=1 install_git_pr_segment
  ok "Mở terminal mới (hoặc \`exec zsh\`) để thấy số PR."
  exit 0
fi

need_sudo
apt_install zsh git curl

ZSH_DIR="${ZSH:-$HOME/.oh-my-zsh}"
ZSH_CUSTOM="${ZSH_CUSTOM:-$ZSH_DIR/custom}"

if [[ -d "$ZSH_DIR" ]]; then
  ok "Oh My Zsh đã có ở $ZSH_DIR"
else
  log "Cài Oh My Zsh"
  RUNZSH=no CHSH=no KEEP_ZSHRC=yes \
    sh -c "$(curl -fsSL "${CURL_RETRY[@]}" https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)"
fi

[[ -f "$HOME/.zshrc" ]] || cp "$ZSH_DIR/templates/zshrc.zsh-template" "$HOME/.zshrc"

clone_plugin() { # clone_plugin <repo-url> <dest>
  local url="$1" dest="$2"
  if [[ -d "$dest/.git" ]]; then
    dim "đã có: $(basename "$dest")"
  else
    log "clone $(basename "$dest")"
    git clone --depth=1 "$url" "$dest"
  fi
}

clone_plugin https://github.com/zsh-users/zsh-autosuggestions      "$ZSH_CUSTOM/plugins/zsh-autosuggestions"
clone_plugin https://github.com/zsh-users/zsh-syntax-highlighting  "$ZSH_CUSTOM/plugins/zsh-syntax-highlighting"
clone_plugin https://github.com/zsh-users/zsh-completions          "$ZSH_CUSTOM/plugins/zsh-completions"
clone_plugin https://github.com/romkatv/powerlevel10k              "$ZSH_CUSTOM/themes/powerlevel10k"

# --- cấu hình .zshrc -----------------------------------------------------------
PLUGINS="git docker docker-compose npm node z zsh-completions zsh-autosuggestions zsh-syntax-highlighting"
set_zsh_plugins "$HOME/.zshrc" "$PLUGINS"
ok "plugins=($PLUGINS)"

# --- JetBrainsMono Nerd Font ----------------------------------------------------
# Phải là bản Nerd Font patched, nếu không mọi icon trong prompt (logo distro,
# folder, git branch) đều ra ô vuông tofu.
#
# KHÔNG dùng MesloLGS NF (font p10k khuyến nghị): nó thiếu sạch khối ký tự tiếng
# Việt có dấu (U+1EA0-U+1EF9), fontconfig phải rơi về Noto Sans — một font
# proportional — nên chữ có dấu lệch bề rộng lẫn baseline giữa lưới monospace.
#
# Phải lấy đúng bản "NerdFontMono": Nerd Fonts phát hành 3 biến thể, bản thường
# ("Nerd Font") có glyph double-width và bản "Propo" thì proportional — cả hai
# đều làm terminal giãn ô gấp đôi. Chỉ bản Mono là single-width.
#
# Ghim tag thay vì master: nerd-fonts đã xoá thư mục patched-fonts khỏi nhánh
# master (repo quá nặng), nên URL master trả 404 — font không cài được mà script
# vẫn chạy tiếp, prompt ra toàn ô vuông hex. Tag cũ vẫn giữ nguyên file.
install_nerd_font() {
  local dir="$HOME/.local/share/fonts"
  local tag="v3.4.0"
  local base="https://github.com/ryanoasis/nerd-fonts/raw/$tag/patched-fonts/JetBrainsMono/Ligatures"
  local variants=("Regular" "Bold" "Italic" "BoldItalic")
  local missing=() v
  for v in "${variants[@]}"; do
    [[ -f "$dir/JetBrainsMonoNerdFontMono-$v.ttf" ]] || missing+=("$v")
  done
  if (( ${#missing[@]} == 0 )); then ok "JetBrainsMono Nerd Font Mono đã có."; return; fi

  log "Tải JetBrainsMono Nerd Font Mono (${#missing[@]} file)"
  mkdir -p "$dir"
  local failed=0
  for v in "${missing[@]}"; do
    if curl -fsSL "${CURL_RETRY[@]}" "$base/$v/JetBrainsMonoNerdFontMono-$v.ttf" -o "$dir/JetBrainsMonoNerdFontMono-$v.ttf"; then
      dim "  JetBrainsMonoNerdFontMono-$v.ttf"
    else
      warn "Không tải được JetBrainsMonoNerdFontMono-$v"; rm -f "$dir/JetBrainsMonoNerdFontMono-$v.ttf"
      failed=1
    fi
  done
  fc-cache -f "$dir" >/dev/null 2>&1 || true
  if (( failed )); then
    warn "Thiếu file font -> prompt p10k sẽ ra ô vuông. Kiểm tra tag '$tag' còn không:"
    warn "  https://github.com/ryanoasis/nerd-fonts/releases"
  else
    ok "JetBrainsMono Nerd Font Mono xong."
  fi
}

# --- font cho terminal ---------------------------------------------------------
# Ubuntu 26.04 dùng Ptyxis; 24.04 trở về trước dùng GNOME Terminal.
set_terminal_font() {
  local font="${TERMINAL_FONT:-JetBrainsMono Nerd Font Mono 11}"
  has gsettings || { warn "Không có gsettings, tự set font terminal giúp nhé."; return; }

  if gsettings list-schemas 2>/dev/null | grep -qx "org.gnome.Ptyxis"; then
    gsettings set org.gnome.Ptyxis use-system-font false
    gsettings set org.gnome.Ptyxis font-name "$font"
    ok "Ptyxis font -> $font"
    return
  fi

  if gsettings list-schemas 2>/dev/null | grep -qx "org.gnome.Terminal.ProfilesList"; then
    local uuid path
    uuid="$(gsettings get org.gnome.Terminal.ProfilesList default 2>/dev/null | tr -d "'")"
    if [[ -n "$uuid" ]]; then
      path="org.gnome.Terminal.Legacy.Profile:/org/gnome/terminal/legacy/profiles:/:${uuid}/"
      gsettings set "$path" use-system-font false
      gsettings set "$path" font "$font"
      ok "GNOME Terminal font -> $font"
      return
    fi
  fi
  warn "Không nhận ra terminal đang dùng — set font '$font' bằng tay nhé."
}

if confirm "Dùng theme Powerlevel10k? (không thì giữ theme hiện tại)"; then
  if grep -qE '^\s*ZSH_THEME=' "$HOME/.zshrc"; then
    backup_file "$HOME/.zshrc"
    sed -i 's|^\s*ZSH_THEME=.*|ZSH_THEME="powerlevel10k/powerlevel10k"|' "$HOME/.zshrc"
  else
    ensure_line "$HOME/.zshrc" 'ZSH_THEME="powerlevel10k/powerlevel10k"'
  fi
  ok 'ZSH_THEME="powerlevel10k/powerlevel10k"'

  install_nerd_font
  set_terminal_font

  # Áp config p10k dựng sẵn (rainbow, many icons, nerdfont-v3) -> khỏi phải
  # chạy lại `p10k configure` trên máy mới.
  P10K_SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/p10k.zsh"
  if [[ -f "$P10K_SRC" ]]; then
    if [[ -f "$HOME/.p10k.zsh" ]] && ! cmp -s "$P10K_SRC" "$HOME/.p10k.zsh"; then
      cp "$HOME/.p10k.zsh" "$HOME/.p10k.zsh.bak"
      dim "backup config cũ -> ~/.p10k.zsh.bak"
    fi
    cp "$P10K_SRC" "$HOME/.p10k.zsh"
    ok "Đã áp ~/.p10k.zsh (chạy \`p10k configure\` nếu muốn đổi)."
  else
    warn "Không thấy $P10K_SRC — chạy \`p10k configure\` sau vậy."
  fi
  ensure_line "$HOME/.zshrc" '[[ ! -f ~/.p10k.zsh ]] || source ~/.p10k.zsh'

  install_git_pr_segment
fi

# --- đặt zsh làm shell mặc định ------------------------------------------------
ZSH_BIN="$(command -v zsh)"
grep -qxF "$ZSH_BIN" /etc/shells || echo "$ZSH_BIN" | sudo tee -a /etc/shells >/dev/null

if [[ "${SHELL:-}" != "$ZSH_BIN" ]]; then
  log "Đổi shell mặc định sang zsh"
  sudo chsh -s "$ZSH_BIN" "$USER" && ok "Shell mặc định: $ZSH_BIN (có hiệu lực sau khi logout)"
else
  ok "zsh đã là shell mặc định."
fi
