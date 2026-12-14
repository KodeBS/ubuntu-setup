#!/usr/bin/env bash
# Gắn ổ cứng phụ vào máy vĩnh viễn: ghi vào /etc/fstab theo UUID nên tự mount
# mỗi lần boot, không phải vào file manager bấm mount thủ công nữa.
#
# Dùng cho ổ data/code gắn thêm (SSD thứ 2, HDD...). Không đụng tới ổ hệ thống.
#
#   ./install.sh                              # menu: chọn ổ, đặt tên
#   DISKS="/dev/sdb=Data" ./install.sh        # không hỏi gì
#   DISKS="/dev/sdb=Data;/dev/sdc=Media" ./install.sh   # nhiều ổ một lượt
#
# Vì sao dùng UUID chứ không phải /dev/sdb1: tên thiết bị do kernel cấp theo thứ
# tự phát hiện, cắm thêm ổ hoặc đổi khe M.2 là nvme0n1 <-> nvme1n1 hoán vị nhau
# ngay. UUID nằm trong superblock của filesystem nên không bao giờ đổi.
#
# Env var:
#   DISKS       "dev=Tên" ngăn nhau bằng ';'. Bỏ trống -> hiện menu chọn.
#   DISK_FORMAT never (mặc định) | empty | force
#                 never = chỉ mount ổ đã có filesystem, không format gì hết
#                 empty = ổ chưa có filesystem thì mới format
#                 force = format lại kể cả khi có dữ liệu (hỏi xác nhận 'yes')
#   DISK_FS     ext4 (mặc định) | xfs — filesystem dùng khi format
#   DISK_MOUNT_BASE  mặc định $HOME — mount point là $DISK_MOUNT_BASE/<Tên>
#   DISK_BOOKMARK    true (mặc định) — thêm vào sidebar của Files
#   DISK_REMOVE_LOST_FOUND  true (mặc định) — xoá lost+found sau khi format
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/../lib/common.sh"

require_ubuntu

# In khối comment đầu file, dừng ở dòng code đầu tiên (giống 2 dispatcher).
[[ "${1:-}" == --help || "${1:-}" == -h ]] && {
  awk 'NR>1 && /^#/ { sub(/^# ?/, ""); print; next } NR>1 { exit }' "$0"; exit 0; }

DISKS="${DISKS:-}"
DISK_FORMAT="${DISK_FORMAT:-never}"
DISK_FS="${DISK_FS:-ext4}"
DISK_MOUNT_BASE="${DISK_MOUNT_BASE:-$HOME}"
DISK_BOOKMARK="${DISK_BOOKMARK:-true}"
DISK_REMOVE_LOST_FOUND="${DISK_REMOVE_LOST_FOUND:-true}"

FSTAB=/etc/fstab
MARK='# ubuntu-setup:disks'   # dấu nhận biết dòng do script này thêm, để uninstall gỡ đúng

case "$DISK_FORMAT" in never|empty|force) ;; *) die "DISK_FORMAT không hợp lệ: $DISK_FORMAT (never|empty|force)" ;; esac
case "$DISK_FS"     in ext4|xfs)          ;; *) die "DISK_FS không hỗ trợ: $DISK_FS (ext4|xfs)" ;; esac

need_sudo
has lsblk    || die "Thiếu lsblk (gói util-linux)."
has partprobe || apt_install parted
has parted   || apt_install parted
[[ "$DISK_FS" == xfs ]] && ! has mkfs.xfs && apt_install xfsprogs

# --- nhận diện ổ hệ thống ------------------------------------------------------
# Ổ nào đang chứa /, /boot, /boot/efi, /home hoặc swap thì tuyệt đối không đụng.

# Trả về các ổ VẬT LÝ nằm dưới một thiết bị bất kỳ.
#
# Không dùng PKNAME: nó chỉ cho ra cha TRỰC TIẾP. Với root nằm trên LVM/LUKS/RAID
# thì cha trực tiếp của /dev/mapper/... là partition (hoặc rỗng), không phải tên ổ
# -> so khớp với danh sách ổ luôn trượt, và ổ hệ thống lọt vào danh sách "gắn thêm
# được". `lsblk -s` liệt kê toàn bộ tổ tiên nên đi tới tận ổ vật lý, và xử lý được
# cả RAID (một thiết bị nằm trên NHIỀU ổ). Phải có -l: mặc định lsblk vẽ cây bằng
# ký tự ├─└─ và chúng dính vào tên thiết bị.
holder_disks() { # holder_disks <thiết bị> -> /dev/<ổ>...
  lsblk -nslo NAME,TYPE "$1" 2>/dev/null | awk '$2=="disk" { print "/dev/"$1 }'
}

system_disks() {
  local mp src fstype name type
  for mp in / /boot /boot/efi /home; do
    # -v (--nofsroot): với btrfs subvolume SOURCE có dạng "/dev/sda2[/@]" — không
    # phải đường dẫn block device, check -b trượt và ổ hệ thống lọt ra ngoài.
    src="" fstype=""
    read -r src fstype < <(findmnt -nvo SOURCE,FSTYPE --target "$mp" 2>/dev/null || true)
    [[ -n "$src" ]] || continue
    if [[ -b "$src" ]]; then
      holder_disks "$src"
    elif [[ "$fstype" == zfs ]]; then
      # ZFS: SOURCE là dataset ("rpool/ROOT/ubuntu"); ổ thật nằm trong vdev của pool.
      has zpool || die "$mp nằm trên ZFS nhưng thiếu lệnh zpool — không xác định được ổ hệ thống."
      while read -r name _; do
        [[ -b "$name" ]] && holder_disks "$name"
      done < <(sudo zpool list -vHP "${src%%/*}" 2>/dev/null || true)
    fi
  done
  # swap trên partition (swapfile thì nằm trong / nên đã tính ở trên)
  while read -r name type _; do
    [[ "$type" == partition && -b "$name" ]] || continue
    holder_disks "$name"
  done < <(tail -n +2 /proc/swaps 2>/dev/null || true)
}

SYS_DISKS="$(system_disks | sort -u)"
# Không nhận ra ổ hệ thống nào thì dừng hẳn, đừng coi mọi ổ là "gắn thêm được".
[[ -n "$SYS_DISKS" ]] || die "Không xác định được ổ hệ thống — dừng để tránh đụng nhầm ổ."
is_system_disk() { grep -qxF -- "$1" <<<"$SYS_DISKS"; }

# Tên partition đầu tiên: nvme/mmc/loop chèn thêm 'p' trước số.
part1_of() {
  case "$1" in
    *nvme*|*mmcblk*|*loop*) echo "${1}p1" ;;
    *)                      echo "${1}1"  ;;
  esac
}

# --- liệt kê ổ có thể gắn ------------------------------------------------------
candidates() { # -> "dev size model fstype-của-partition-đầu"
  local dev size model
  while read -r dev size model; do
    is_system_disk "$dev" && continue
    printf '%s\t%s\t%s\n' "$dev" "$size" "${model:-?}"
  done < <(lsblk -dpno NAME,SIZE,MODEL,TYPE | awk '$NF=="disk" { $NF=""; print }')
}

describe_disk() { # mô tả ngắn nội dung ổ, để người dùng khỏi chọn nhầm
  local dev="$1" n out="" size fstype label
  n="$(lsblk -no NAME "$dev" | tail -n +2 | wc -l)"
  if (( ! n )); then
    # Không có partition chưa chắc là trống: filesystem/LVM PV/LUKS có thể nằm
    # thẳng trên cả ổ.
    fstype="$(lsblk -dno FSTYPE "$dev" 2>/dev/null || true)"
    if [[ -n "$fstype" ]]; then echo "$fstype trên cả ổ (không có bảng phân vùng)"
    else echo "chưa chia phân vùng (trống)"; fi
    return
  fi
  # Thứ tự SIZE,FSTYPE,LABEL là cố ý: cột rỗng bị lsblk gộp mất, nên đặt cột
  # chắc chắn có giá trị lên đầu và cột có thể chứa dấu cách (LABEL) xuống cuối.
  while read -r size fstype label; do
    out+="${out:+ | }${fstype:-chưa format} $size${label:+ \"$label\"}"
  done < <(lsblk -no SIZE,FSTYPE,LABEL "$dev" | tail -n +2)
  echo "$out"
}

pick_disks_interactive() {
  local -a devs=() ; local line dev size model i=1
  while IFS=$'\t' read -r dev size model; do devs+=("$dev|$size|$model"); done < <(candidates)
  # Máy chỉ có một ổ là chuyện bình thường -> không coi là lỗi, để `install.sh
  # --all` không báo module này fail.
  (( ${#devs[@]} )) || { warn "Máy không có ổ nào ngoài ổ hệ thống — bỏ qua."; exit 0; }

  echo "Ổ có thể gắn thêm:"
  for line in "${devs[@]}"; do
    IFS='|' read -r dev size model <<<"$line"
    printf "  %d) %-16s %-8s %-24s %s\n" "$i" "$dev" "$size" "$model" "$(describe_disk "$dev")"
    i=$((i + 1))
  done
  echo
  have_tty || { warn "Không có tty để hiện menu — dùng DISKS=\"/dev/sdX=Tên\" nếu muốn chạy tự động."; exit 0; }
  local -a picks=()
  read -r -p "Chọn ổ (vd: 1 2): " -a picks </dev/tty || true
  # Không chọn gì là ý muốn hợp lệ ("thôi không gắn ổ nào"), không phải lỗi —
  # `install.sh --all` không nên báo module này fail chỉ vì người dùng bấm Enter.
  (( ${#picks[@]} )) || { dim "Không chọn ổ nào — bỏ qua."; exit 0; }

  local p name
  for p in "${picks[@]}"; do
    [[ "$p" =~ ^[0-9]+$ ]] && (( p >= 1 && p <= ${#devs[@]} )) || { warn "Bỏ qua: $p"; continue; }
    IFS='|' read -r dev size model <<<"${devs[p-1]}"
    read -r -p "Tên thư mục cho $dev (vd: Workspaces): " name </dev/tty || true
    [[ -n "$name" ]] || { warn "Không đặt tên, bỏ qua $dev"; continue; }
    SPECS+=("$dev=$name")
  done
}

# --- fstab ---------------------------------------------------------------------
# Ghi qua file tạm rồi validate; hỏng cú pháp fstab là lần boot sau vào emergency
# shell, nên luôn có backup và luôn kiểm tra (fstab_ok) TRƯỚC khi ghi đè.
fstab_write() { # fstab_write <nội dung mới trên stdin>
  local tmp bak
  tmp="$(mktemp)"
  cat >"$tmp"
  if ! fstab_ok "$FSTAB" "$tmp"; then
    warn "fstab mới có lỗi mà bản hiện tại không có — giữ nguyên /etc/fstab:"
    sudo findmnt --verify -F "$tmp" 2>&1 | grep -E '\[E\]|parse' | sed 's/^/    /' >&2 || true
    rm -f "$tmp"
    die "Huỷ thay đổi fstab."
  fi
  # Giữ đường dẫn backup trong biến. KHÔNG dò lại bằng `ls -1t *.bak-*`: `cp -a`
  # giữ nguyên mtime của file nguồn, nên thứ tự theo mtime không phải thứ tự tạo
  # -> lúc cần rollback có thể vớ nhầm một bản backup cũ của lần chạy trước.
  bak="${FSTAB}.bak-$(ts)"
  sudo cp -a "$FSTAB" "$bak"
  sudo cp "$tmp" "$FSTAB"
  rm -f "$tmp"
}

# Gỡ mọi dòng đang trỏ tới mount point này (kèm dòng đánh dấu ngay trên nó).
fstab_drop_mount() { # fstab_drop_mount <mount-point>
  local mp="$1"
  awk -v mp="$mp" -v mark="$MARK" '
    $0 ~ "^"mark { hold = $0; next }                 # giữ lại dòng đánh dấu, chờ xem dòng sau
    {
      if ($2 == mp) { hold = ""; next }              # đúng mount point -> bỏ cả cặp
      if (hold != "") { print hold; hold = "" }
      print
    }
    END { if (hold != "") print hold }
  ' "$FSTAB"
}

# --- sidebar của Files ---------------------------------------------------------
# Nautilus giữ bookmarks trong bộ nhớ và ghi đè file khi thoát -> sửa lúc nó đang
# chạy là mất trắng. Tắt nó trước rồi mới ghi.
bookmark_add() { # bookmark_add <path> <tên>
  [[ "$DISK_BOOKMARK" == true ]] || return 0
  local path="$1" name="$2" bm="$HOME/.config/gtk-3.0/bookmarks" uri tmp
  uri="file://${path// /%20}"

  if pgrep -x nautilus >/dev/null 2>&1; then
    nautilus -q >/dev/null 2>&1 || true
    sleep 1
  fi

  mkdir -p "$(dirname "$bm")"
  [[ -f "$bm" ]] || : >"$bm"
  grep -qE "^${uri}( |$)" "$bm" && { ok "Sidebar đã có '$name'."; return 0; }

  backup_file "$bm"
  tmp="$(mktemp)"
  grep -vE "^${uri}( |$)" "$bm" >"$tmp" || true
  printf '%s %s\n' "$uri" "$name" >>"$tmp"
  cat "$tmp" >"$bm"
  rm -f "$tmp"
  ok "Đã thêm '$name' vào sidebar của Files."
}

# --- đọc nội dung ổ ------------------------------------------------------------
# Filesystem ghi được vào fstab. LVM2_member, crypto_LUKS, swap, BitLocker... KHÔNG
# có ở đây: chúng không mount thẳng được, và cũng không có nghĩa là ổ trống.
MOUNTABLE_FS=" ext4 ext3 ext2 xfs btrfs f2fs ntfs ntfs3 exfat vfat "
ESP_GUID=c12a7328-f81f-11d2-ba4b-00a0c93ec93b   # EFI System Partition

# Mọi partition (hoặc chính ổ, nếu filesystem nằm thẳng trên ổ) có filesystem
# mount được, theo thứ tự. In "<thiết bị> <fstype>" mỗi dòng.
#
# Phải xét TẤT CẢ partition chứ không chỉ cái đầu: ổ data Windows có partition 1
# là Microsoft Reserved (không filesystem), dữ liệu NTFS nằm ở partition 2.
mountable_parts() { # mountable_parts <dev>
  local dev="$1" p type fs pt
  while read -r p type; do
    [[ "$type" == disk || "$type" == part ]] || continue
    fs="$(lsblk -dno FSTYPE "$p" 2>/dev/null || true)"
    [[ -n "$fs" && "$MOUNTABLE_FS" == *" $fs "* ]] || continue
    pt="$(lsblk -dno PARTTYPE "$p" 2>/dev/null || true)"
    [[ "${pt,,}" == "$ESP_GUID" ]] && continue
    printf '%s %s\n' "$p" "$fs"
  done < <(lsblk -lpno NAME,TYPE "$dev")
}

# Ổ có CHẮC CHẮN trống không: không có partition, và wipefs không thấy signature
# nào trên chính ổ (filesystem, LVM PV, LUKS, cả bảng phân vùng rỗng). Đọc lỗi thì
# coi như KHÔNG trống — nhầm theo hướng này chỉ là không format, hướng kia là mất dữ liệu.
disk_is_empty() { # disk_is_empty <dev>
  local dev="$1" sigs
  [[ "$(lsblk -lno NAME "$dev" | wc -l)" -eq 1 ]] || return 1
  sigs="$(sudo wipefs -i -O TYPE "$dev" 2>/dev/null)" || return 1
  [[ -z "$sigs" ]]
}

# --- xử lý một ổ ---------------------------------------------------------------
setup_disk() { # setup_disk <dev> <tên>
  local dev name="$2"
  local mp="$DISK_MOUNT_BASE/$name"
  local part fstype uuid opts

  # Chuẩn hoá: /dev/disk/by-id/... là symlink, so chuỗi với SYS_DISKS sẽ trượt.
  dev="$(readlink -f -- "$1")"
  [[ -b "$dev" ]] || { err "Không thấy thiết bị: $1"; return 1; }
  # Chỉ nhận NGUYÊN Ổ. Partition (vd /dev/nvme0n1p3 — phân vùng Windows nằm trên ổ
  # hệ thống) không khớp tên nào trong SYS_DISKS nên lọt qua check ổ hệ thống, và
  # nhánh format sẽ wipefs thẳng vào nó.
  [[ "$(lsblk -dno TYPE "$dev" 2>/dev/null || true)" == disk ]] \
    || { err "$1 không phải một ổ nguyên — chỉ định ổ (vd /dev/sdb), không phải partition."; return 1; }
  is_system_disk "$dev" && { err "$dev là ổ hệ thống — từ chối đụng vào."; return 1; }
  [[ -n "$name" ]] || { err "$dev: chưa đặt tên thư mục."; return 1; }
  [[ "$name" == */* ]] && { err "Tên không được chứa '/': $name"; return 1; }
  # fstab phân tách cột bằng khoảng trắng; mount point có dấu cách phải được mã
  # hoá thành \040. Thay vì tự mã hoá rồi mọi lệnh sau (findmnt, umount, awk so
  # cột $2) đều phải giải mã lại, chặn thẳng ở đây cho gọn và rõ.
  [[ "$name" == *[[:space:]]* ]] && { err "Tên không được chứa dấu cách: '$name'"; return 1; }

  printf "${C_BLUE}────── %s -> %s ──────${C_RESET}\n" "$dev" "$mp"

  # Ổ đã mount ở chỗ khác thì dừng, không giật mount point khỏi tay ai.
  local busy
  busy="$(lsblk -no MOUNTPOINT "$dev" | grep -v '^$' | grep -vxF "$mp" || true)"
  [[ -z "$busy" ]] || { err "$dev đang mount ở: $busy — umount trước đã."; return 1; }

  # --- chọn partition để dùng --------------------------------------------------
  local -a found=()
  mapfile -t found < <(mountable_parts "$dev")
  part="" fstype=""
  if (( ${#found[@]} )); then
    read -r part fstype <<<"${found[0]}"
    (( ${#found[@]} > 1 )) && warn "$dev có ${#found[@]} phân vùng mount được — chỉ gắn $part ($fstype)."
  fi

  # --- có cần format không -----------------------------------------------------
  # Chỉ format khi ổ CHẮC CHẮN trống (disk_is_empty). "Không tìm thấy filesystem
  # mount được" KHÔNG đồng nghĩa với trống: LVM PV, LUKS, BitLocker, bảng phân vùng
  # lạ đều rơi vào trường hợp đó.
  local do_format=0
  case "$DISK_FORMAT" in
    never|empty)
      if [[ -z "$part" ]]; then
        if ! disk_is_empty "$dev"; then
          err "$dev không có filesystem nào mount được nhưng KHÔNG trống ($(describe_disk "$dev"))."
          err "  Không format. Chắc chắn muốn xoá sạch thì chạy lại với DISK_FORMAT=force."
          return 1
        fi
        [[ "$DISK_FORMAT" == empty ]] \
          || { err "$dev chưa có filesystem. Chạy lại với DISK_FORMAT=empty để format."; return 1; }
        do_format=1
      fi ;;
    force) do_format=1 ;;
  esac

  if (( do_format )); then
    local what="ổ trống"
    disk_is_empty "$dev" || what="ĐANG CÓ DỮ LIỆU: $(describe_disk "$dev")"
    confirm_danger "Sắp format $dev ($what) — mất sạch, không khôi phục được." \
      || { warn "Bỏ qua $dev."; return 1; }

    # `set -e` KHÔNG có tác dụng ở đây: hàm này được gọi dạng `setup_disk ... ||
    # FAILED+=(...)`, mà bash tắt errexit trong toàn bộ thân hàm khi lời gọi nằm
    # bên trái `||`. Nên mọi lệnh phá huỷ dưới đây phải tự kiểm tra exit code —
    # không thì wipefs hỏng vẫn chạy tiếp tới parted rồi mkfs.
    log "Xoá bảng phân vùng cũ và tạo GPT mới trên $dev"
    sudo wipefs -a "$dev"            || { err "wipefs $dev thất bại."; return 1; }
    sudo parted -s "$dev" mklabel gpt || { err "Tạo bảng phân vùng GPT thất bại."; return 1; }
    sudo parted -s -a optimal "$dev" mkpart "$name" "$DISK_FS" 1MiB 100% \
      || { err "Tạo phân vùng trên $dev thất bại."; return 1; }
    sudo partprobe "$dev" || true    # kernel có thể đã tự nạp lại, không phải lỗi
    sudo udevadm settle; sleep 1

    part="$(part1_of "$dev")"
    [[ -b "$part" ]] || { err "Không thấy partition $part sau khi tạo."; return 1; }

    log "Format $part ($DISK_FS, label '$name')"
    case "$DISK_FS" in
      # -m 1: ext4 mặc định giữ 5% cho root — trên ổ 500G là mất đứt 25G, ổ data
      # không cần nhiều thế.
      ext4) sudo mkfs.ext4 -F -L "$name" -m 1 "$part" ;;
      xfs)  sudo mkfs.xfs  -f -L "$name" "$part" ;;
    esac || { err "Format $part thất bại."; return 1; }
    fstype="$DISK_FS"
  fi

  [[ -n "$part" ]] || { err "$dev không có partition nào dùng được."; return 1; }

  uuid="$(sudo blkid -s UUID -o value "$part")"
  [[ -n "$uuid" ]] || { err "Không đọc được UUID của $part."; return 1; }

  # --- mount options -----------------------------------------------------------
  # nofail: ổ hỏng/tháo ra thì máy vẫn boot bình thường thay vì rơi vào emergency.
  # x-gvfs-hide: giấu mục "thiết bị" (có nút eject) trong sidebar — đã có bookmark
  # rồi, để cả hai vừa trùng vừa dễ bấm nhầm eject.
  opts="defaults,nofail,x-gvfs-hide"
  local chown_after=1
  case "$fstype" in
    ntfs|ntfs3|exfat|vfat)
      # FS không có khái niệm owner POSIX -> gán quyền bằng mount option.
      opts+=",uid=$(id -u),gid=$(id -g),umask=022"
      chown_after=0 ;;
  esac

  log "Tạo mount point $mp"
  sudo mkdir -p "$mp" || { err "Không tạo được $mp."; return 1; }

  log "Ghi /etc/fstab (UUID=$uuid)"
  { fstab_drop_mount "$mp"
    printf '%s %s\n' "$MARK" "$name"
    printf 'UUID=%s %s %s %s 0 2\n' "$uuid" "$mp" "$fstype" "$opts"
  } | fstab_write || return 1   # chạy trong subshell của pipeline: die bên trong không dừng được hàm này

  sudo systemctl daemon-reload
  if findmnt "$mp" >/dev/null 2>&1; then
    sudo umount "$mp" || { err "Không umount được $mp (đang có tiến trình dùng?)."; return 1; }
  fi

  # Đổi label ở đây, giữa umount và mount, vì hai lý do:
  #   1. e2label ghi thẳng superblock; làm khi filesystem đang mount là thao tác
  #      không được khuyến khích và bản e2fsprogs mới có thể từ chối.
  #   2. Label mới nằm trên đĩa ngay, nhưng lsblk / /dev/disk/by-label lấy từ
  #      database của udev — không có event thì udev vẫn trả giá trị cũ, nhìn cứ
  #      tưởng lệnh không ăn. Lệnh mount ngay sau đó phát ra event 'change' nên
  #      udev tự probe lại, khỏi phải udevadm trigger bằng tay.
  # Label chính là chữ hiện ở mục thiết bị trong Files và trong app Disks.
  if [[ "$fstype" == ext4 ]] && has e2label; then
    local cur; cur="$(sudo e2label "$part" 2>/dev/null || true)"
    if [[ "$cur" != "$name" ]]; then
      if findmnt --source "$part" >/dev/null 2>&1; then
        warn "$part đang mount ở chỗ khác, không đổi label được (giữ '${cur:-<trống>}')."
      else
        sudo e2label "$part" "$name"
        ok "Đổi label: '${cur:-<trống>}' -> '$name'"
      fi
    fi
  fi

  sudo mount "$mp" || { err "Mount $mp thất bại."; return 1; }
  ok "Đã mount $part -> $mp"

  if (( chown_after )); then
    sudo chown "$(id -u):$(id -g)" "$mp"
    sudo chmod 755 "$mp"
    ok "Chủ sở hữu: $USER (ghi file không cần sudo)."
  fi

  # lost+found do mkfs.ext4 tạo, dùng để hứng file mồ côi khi fsck sửa lỗi. Nó
  # không có dấu chấm đầu tên nên luôn hiện trong file manager. Xoá đi cho gọn;
  # khi nào fsck cần, nó tự hỏi tạo lại.
  if (( do_format )) && [[ "$DISK_REMOVE_LOST_FOUND" == true && -d "$mp/lost+found" ]]; then
    sudo rmdir "$mp/lost+found" 2>/dev/null \
      && dim "  đã xoá $mp/lost+found (fsck sẽ tự tạo lại khi cần)" \
      || warn "lost+found không rỗng, giữ nguyên."
  fi

  bookmark_add "$mp" "$name"
  df -h "$mp" | tail -1
}

# --- chạy ----------------------------------------------------------------------
SPECS=()
if [[ -n "$DISKS" ]]; then
  IFS=';' read -r -a SPECS <<<"$DISKS"
else
  pick_disks_interactive
fi
(( ${#SPECS[@]} )) || die "Không có ổ nào để gắn."

FAILED=()
for spec in "${SPECS[@]}"; do
  # Chỉ cắt khoảng trắng thừa hai đầu. KHÔNG dùng "${spec// /}" (xoá SẠCH dấu
  # cách): DISKS="/dev/sdb=My Data" sẽ âm thầm thành thư mục "MyData", người dùng
  # không hề biết tên mình đặt đã bị đổi.
  spec="${spec#"${spec%%[![:space:]]*}"}"
  spec="${spec%"${spec##*[![:space:]]}"}"
  [[ -z "$spec" ]] && continue
  [[ "$spec" == *=* ]] || { err "Sai cú pháp (cần dev=Tên): $spec"; FAILED+=("$spec"); continue; }
  echo
  setup_disk "${spec%%=*}" "${spec#*=}" || FAILED+=("$spec")
done

echo
(( ${#FAILED[@]} )) && err "Không xử lý được: ${FAILED[*]}"

cat <<EOF

Ổ đã gắn cố định qua /etc/fstab (theo UUID) — tự mount mỗi lần boot.
  • Kiểm tra:  findmnt --verify   và   lsblk -o NAME,LABEL,SIZE,MOUNTPOINT
  • Sidebar Files: mở lại Files (đã tắt lúc ghi bookmark) là thấy mục mới.
  • Backup fstab nằm ở /etc/fstab.bak-<ngày giờ>.
  • Muốn tháo: ./scripts/disks/uninstall.sh (chỉ gỡ mount, KHÔNG xoá dữ liệu).
EOF

# Có ổ lỗi thì module phải fail, để dispatcher không in ✔.
(( ${#FAILED[@]} == 0 )) || exit 1
