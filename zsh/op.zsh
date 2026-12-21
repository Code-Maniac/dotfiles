# op - Open Project: a new tmux window named after the project, started in it.
#
#   op [--west | --sample] [--splits] <name>
#   op --here
#
# On the host the project is ~/projects/<name>, the same place p looks.
#
# Inside the SDKZ container it is a directory under the workspace's apps folder,
# else a cloned west project of that name. --west looks the name up amongst west
# projects only, including ones that are in the manifest but not cloned.
#
# --sample looks for a sample in any cloned west project, zephyr included: a
# directory below the samples/ folder at the project's root with a
# CMakeLists.txt and a prj.conf or sample.yaml. The name matches the
# end of its path, so `blinky` or `basic/blinky`, and one whose whole path below
# samples/ is the name wins. An ambiguous name lists the matches so a longer one
# can be given.
#
# The window is named with -n, which also turns automatic-rename off for it, so
# the name stays the project rather than becoming whatever runs in it. Host
# windows get a 🏠 in front and container windows a 🐳, so the two stand apart in
# the status bar.
#
# --here opens nothing: it renames the current window after the current directory,
# with the 🏠 or 🐳 for wherever this shell is running. For a window that was not
# opened by op, or one that has since been cd'd into another project.
#
# --splits lays the window out as the | and - bindings in tmux.conf would: a side
# by side split, then the new right hand pane split top and bottom, all three in
# the project. Focus goes back to the full height pane on the left.
#
# Inside the container the tmux server is the host's, so a window opened with -c
# would start a host shell at a path that only exists in here. Instead the window
# runs `docker exec` back into this container at the project directory, as
# tmux/docker-split -w does. The hostname is the container id, as in docker.zsh.
op() {
  local west=0 sample=0 splits=0 here=0 name=""
  while (( $# )); do
    case $1 in
      --west)   west=1 ;;
      --sample) sample=1 ;;
      --splits) splits=1 ;;
      --here)   here=1 ;;
      -h|--help)
        print "usage: op [--west | --sample] [--splits] <name>"
        print "       op --here"
        print "  host       open ~/projects/<name>"
        print "  container  open apps/<name>, else the west project <name>"
        print "  --west     container only: any project in the west manifest"
        print "  --sample   container only: a sample within the workspace, e.g. hello-nafe"
        print "  --splits   also split the window | and then -"
        print "  --here     rename this window after the current directory"
        return 0
        ;;
      -*) print -u2 "op: unknown option '$1'"; return 1 ;;
      *)  name=$1 ;;
    esac
    shift
  done

  if (( here )); then
    if [[ -n $name ]] || (( west || sample || splits )); then
      print -u2 "op: --here takes no name and no other options"
      return 1
    fi
    if [[ -z ${TMUX} ]]; then
      print -u2 "op: not inside tmux"
      return 1
    fi
    local icon="🏠"
    [[ -n ${SDKZ_IMAGE_VERSION:-} ]] && icon="🐳"
    # -t the pane, so it is this shell's window that is renamed rather than
    # whichever one the client is looking at. Like new-window -n, a rename turns
    # automatic-rename off for the window, so the name stays.
    tmux rename-window -t "$TMUX_PANE" "$icon ${PWD:t}"
    return
  fi

  if [[ -z $name ]]; then
    print -u2 "usage: op [--west | --sample] [--splits] <name>"
    return 1
  fi
  if (( west && sample )); then
    print -u2 "op: --west and --sample do not go together"
    return 1
  fi
  if [[ -z ${TMUX} ]]; then
    print -u2 "op: not inside tmux"
    return 1
  fi

  # how each pane is started: in the directory on the host, by a command that
  # re-enters the container inside it
  local dir="" label="🏠 $name"
  local -a start
  if [[ -z ${SDKZ_IMAGE_VERSION:-} ]]; then
    if (( west || sample )); then
      print -u2 "op: --west and --sample only apply inside the sdkz container"
      return 1
    fi
    dir=~/projects/$name
    if [[ ! -d $dir ]]; then
      print -u2 "op: no such project '$name' in ~/projects"
      return 1
    fi
    start=(-c "$dir")
  else
    if (( west )); then
      # --all so a project that is inactive but cloned is still found; one that
      # was never cloned has no directory, which is reported below.
      local line
      for line in ${(f)"$(west list --all -f '{name} {abspath}' 2>/dev/null)"}; do
        [[ ${line%% *} == $name ]] && { dir=${line#* }; break }
      done
      if [[ -z $dir ]]; then
        print -u2 "op: no project '$name' in the west manifest"
        return 1
      fi
      if [[ ! -d $dir ]]; then
        print -u2 "op: west project '$name' is not cloned at $dir"
        return 1
      fi
    elif (( sample )); then
      local -a matches=(${(M)${(f)"$(_op-samples)"}:#*/$name})
      local -a exact=(${(M)matches:#*/samples/$name})
      (( ${#exact} == 1 )) && matches=($exact)
      if (( ${#matches} == 0 )); then
        print -u2 "op: no sample matching '$name'"
        return 1
      fi
      if (( ${#matches} > 1 )); then
        local top=$(_op-workspace)
        print -u2 "op: '$name' matches ${#matches} samples, give more of the path:"
        print -u2 -l -- "  "${^matches#$top/}
        return 1
      fi
      dir=$matches[1]
      name=${dir:t}
    else
      local apps
      apps=$(vt-apps-dir 2>/dev/null)
      if [[ -n $apps && -d $apps/$name ]]; then
        dir=$apps/$name
      else
        dir=$(vt-project-dir $name 2>/dev/null)
      fi
      if [[ -z $dir ]]; then
        print -u2 "op: no app or cloned west project '$name'"
        return 1
      fi
    fi

    # (q) because tmux hands this string to the host's sh
    label="🐳 $name"
    start=("docker exec -it -e TERM -e COLORTERM -e TMUX -e TMUX_PANE -w ${(q)dir} ${(q)HOST} zsh")
  fi

  # Pane ids rather than relative targets, so each split lands in the pane meant
  # for it whatever the focus is doing in between.
  local main right
  main=$(tmux new-window -P -F '#{pane_id}' -n "$label" $start) || return
  (( splits )) || return 0

  right=$(tmux split-window -h -P -F '#{pane_id}' -t "$main" $start) || return
  tmux split-window -v -t "$right" $start || return
  tmux select-pane -t "$main"
}

# The west topdir, which sample paths are shown relative to.
_op-workspace() { west topdir 2>/dev/null }

# Every sample directory in the workspace, one absolute path per line: below the
# samples folder at the root of each cloned west project (the same folders the
# sample helper in vt.zsh uses), at any depth. Also used by the completion.
_op-samples() {
  local line root file
  for line in ${(f)"$(_vt-projects)"}; do
    root=${line#* }/samples
    [[ -d $root ]] || continue
    for file in ${(f)"$(find $root \( -name build -o -name .git \) -prune -o \
        -name CMakeLists.txt -print 2>/dev/null)"}; do
      [[ -f ${file:h}/prj.conf || -f ${file:h}/sample.yaml ]] && print -r -- ${file:h}
    done
  done | sort
}
