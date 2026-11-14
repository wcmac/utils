echo "Loaded $0"


# OPTIONS ------------------------------------------------------------------------------------------

setopt AUTO_CD                          # cd to a directory just by typing its name
setopt NO_AUTO_REMOVE_SLASH             # removing trailing slashes is a problem for rsync

# make zsh use the same notion of word as bash
# so that meta-delete deletes paths segment by segment
autoload -U select-word-style
select-word-style bash

# zmv: pattern-based bulk file renaming, e.g. zmv '(*).orig' '$1'
autoload -Uz zmv


# PATH ---------------------------------------------------------------------------------------------

path=("/opt/homebrew/bin" "$HOME/utils/bin" "$HOME/.local/bin" $path)


# PROMPT -------------------------------------------------------------------------------------------

# %F{cyan} changes the color to cyan
# %n      prints the username
# %m      prints the hostname
# %~      prints the current directory, relative to home
# %#      prints % normally, or # if running as superuser
# %f      resets the color
PROMPT='%F{cyan}%n@%m:%~%f %# '


# BINDKEY ------------------------------------------------------------------------------------------

bindkey "${terminfo[kcuu1]}" up-line-or-search
bindkey "${terminfo[kcud1]}" down-line-or-search


# ALIASES ------------------------------------------------------------------------------------------

# listing
alias ls='ls -F -b -G -h'               # classify, print escapes, use color, use units
alias ll='ls -lh'                        # long format
alias lt='ls -lht'                       # long format, sorted by time

# getting around
cd () { pushd "${1:-$HOME}" ; ls ; }
alias b='popd'

# moving files
mv () { /bin/mv -i "$@" ; }             # prompt before overwriting file
cp () { /bin/cp -i "$@" ; }             # prompt before overwriting file
# Recoverable rm: moves files to the Finder Trash instead of deleting them (Put Back works).
# rm-style flags are ignored, except that -f silences missing-file errors.
# Args after -- are always filenames. For real deletion, use `command rm` or nuke.
rm () {
  local -a files; local f force=0 opts=1 rc=0
  for f in "$@"; do
    if (( opts )) && [[ $f == -* ]]; then
      [[ $f == -- ]] && opts=0
      [[ $f == -*f* ]] && force=1
    elif [[ -e $f || -L $f ]]; then
      [[ $f == -* ]] && f=./$f      # /usr/bin/trash rejects args starting with -
      files+=("$f")
    elif (( ! force )); then
      print -u2 "rm: $f: No such file or directory"; rc=1
    fi
  done
  if (( ${#files} )); then /usr/bin/trash "${files[@]}" || rc=$?; fi
  return rc
}
nuke () { /bin/rm -r "$@" ; }

# default flags
alias du='du -h'
alias df='df -H'
alias grep='grep -E --color=auto'
alias rsync='rsync -ahv --progress'

# other conveniences
loc () { find . -name "*$1*" -print; }
ogc () { open -a 'GraphicConverter 12' "$@" ; }
datestamp () { date +%Y%m%d-%H%M%S ; }
