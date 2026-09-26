# p10k-git-pr.zsh — Powerlevel10k segment showing the GitHub PR number of the current branch.
# Requires: powerlevel10k, gh (logged in: `gh auth login`).
# Install: copy this file to ~/.p10k-git-pr.zsh and add to ~/.zshrc AFTER `source ~/.p10k.zsh`:
#   [[ -f ~/.p10k-git-pr.zsh ]] && source ~/.p10k-git-pr.zsh

##################[ git_pr: pull request number of the current branch (via gh) ]##################
# Shows "#123" next to the branch when a PR exists for it; red with "!" when the PR has merge conflicts. Result is cached per repo+branch in
# ~/.cache/p10k-git-pr and refreshed in the background every 3 minutes, so the prompt stays fast.
# Run `git-pr-refresh` to force a refresh (e.g. right after `gh pr create`).
typeset -g _P9K_GIT_PR_CACHE_DIR=${XDG_CACHE_HOME:-$HOME/.cache}/p10k-git-pr
typeset -g _P9K_GIT_PR_TTL_MIN=3
function git-pr-refresh() { command rm -rf -- "$_P9K_GIT_PR_CACHE_DIR"; }
function prompt_git_pr() {
  (( $+commands[gh] )) || return
  local -a info
  info=( ${(f)"$(command git rev-parse --show-toplevel --abbrev-ref HEAD 2>/dev/null)"} ) || return
  (( $#info == 2 )) || return
  local root=$info[1] branch=$info[2]
  [[ $branch == HEAD ]] && return
  local key=${${root//\//_}}__${branch//\//_}
  local f=$_P9K_GIT_PR_CACHE_DIR/$key
  # refresh in background if missing or older than TTL
  if [[ ! -e $f || -z $f(#qN.mm-$_P9K_GIT_PR_TTL_MIN) ]]; then
    if [[ ! -e $f.lock || -z $f.lock(#qN.mm-1) ]]; then
      command mkdir -p -- "$_P9K_GIT_PR_CACHE_DIR"
      : >| "$f.lock"
      ( cd -q -- "$root" 2>/dev/null &&
        out=$(command gh pr list --head "$branch" --state all --limit 1 \
                --json number,state,mergeable -q '.[0] | "\(.number) \(.state) \(.mergeable)"' 2>/dev/null)
        print -r -- "${out:--}" >| "$f.tmp" && command mv -f -- "$f.tmp" "$f"
        command rm -f -- "$f.lock"
      ) >/dev/null 2>&1 &!
    fi
  fi
  [[ -r $f ]] || return
  local num state mergeable
  read -r num state mergeable < "$f"
  [[ $num == <-> ]] || return
  # green = open · red = open with merge conflicts · magenta = merged · grey = closed
  local bg=2 fg=0 text="#$num"
  case $state:$mergeable in
    OPEN:CONFLICTING) bg=1 fg=254 text="#$num !" ;;
    OPEN:*)           bg=2 ;;
    MERGED:*)         bg=5 fg=254 ;;
    CLOSED:*)         bg=8 fg=254 ;;
  esac
  p10k segment -b $bg -f $fg -t "%B$text%b"
}

# Insert the segment as its own powerline block (with the arrow separator) right after `vcs`,
# or append if vcs is absent.
if (( ! ${POWERLEVEL9K_LEFT_PROMPT_ELEMENTS[(I)git_pr*]} )); then
  local _i=${POWERLEVEL9K_LEFT_PROMPT_ELEMENTS[(I)vcs]}
  if (( _i )); then
    POWERLEVEL9K_LEFT_PROMPT_ELEMENTS[_i]=(vcs git_pr)
  else
    POWERLEVEL9K_LEFT_PROMPT_ELEMENTS+=(git_pr)
  fi
  unset _i
fi
(( $+functions[p10k] )) && p10k reload
