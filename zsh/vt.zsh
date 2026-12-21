# Helpers for working inside the SDKZ container. Sourced from zshrc only when
# SDKZ_IMAGE_VERSION is set, so these never appear on the host.

# The workspace's apps directory: the apps folder at the west topdir, where the
# container mounts the host's apps. Not the manifest repo's own apps folder,
# which holds only the apps committed with it. Used by app, vtbuild and op.
vt-apps-dir() {
  local topdir
  topdir=$(west topdir 2>/dev/null) || return 1
  [[ -d $topdir/apps ]] || return 1
  print -r -- $topdir/apps
}

# Every west project that is cloned, one "name abspath" per line. --all so a
# project that is inactive but cloned is still found; one that was never cloned
# has no directory and is left out.
_vt-projects() {
  local line
  for line in ${(f)"$(west list --all -f '{name} {abspath}' 2>/dev/null)"}; do
    [[ -d ${line#* } ]] && print -r -- $line
  done
}

# vt-project-dir <name> - where the named west project is cloned.
vt-project-dir() {
  local line
  for line in ${(f)"$(_vt-projects)"}; do
    [[ ${line%% *} == $1 ]] && { print -r -- ${line#* }; return 0 }
  done
  return 1
}

# The root of the west project the current directory is in. Projects nest
# (sdkz_ct2klib_pub sits inside sdkz_ct2klib_priv), so the deepest one wins.
_vt-current-project-dir() {
  local line dir best=""
  for line in ${(f)"$(_vt-projects)"}; do
    dir=${line#* }
    [[ $PWD == $dir || $PWD == $dir/* ]] && (( ${#dir} > ${#best} )) && best=$dir
  done
  [[ -n $best ]] && print -r -- $best
}

# Every sample in the workspace, one "project abspath" per line: each directory
# directly inside the samples folder at the root of a cloned west project.
_vt-samples() {
  local line dir
  for line in ${(f)"$(_vt-projects)"}; do
    for dir in ${line#* }/samples/*(/N); do
      print -r -- "${line%% *} $dir"
    done
  done
}

# MCUboot's Zephyr application, which app offers as `mcuboot`.
vt-mcuboot-app-dir() {
  local dir
  dir=$(vt-project-dir mcuboot) || return 1
  [[ -d $dir/boot/zephyr ]] || return 1
  print -r -- $dir/boot/zephyr
}

_vt-cd-under() {
  local cmd=$1 root=$2 name=$3
  if [[ -z $root ]]; then
    print -u2 "$cmd: not inside an sdkz west workspace"
    return 1
  fi
  if [[ -n $name && ! -d $root/$name ]]; then
    print -u2 "$cmd: no such directory '$name' in $root"
    return 1
  fi
  cd -- $root${name:+/$name}
}

# app [name] - cd into an app, or into the apps folder itself when no name is
# given. `app mcuboot` goes to MCUboot's Zephyr application
# (bootloader/mcuboot/boot/zephyr), unless an app of that name exists.
app() {
  local apps
  apps=$(vt-apps-dir)
  if [[ $1 == mcuboot && ! -d $apps/mcuboot ]]; then
    local dir
    dir=$(vt-mcuboot-app-dir) || { print -u2 "app: mcuboot's boot/zephyr is not in this workspace"; return 1 }
    cd -- $dir
    return
  fi
  _vt-cd-under app "$apps" $1
}

# mod [project] - cd into a cloned west project by its west name, or with none
# given, to the root of the project the current directory is in.
mod() {
  local dir
  if [[ -z $1 ]]; then
    dir=$(_vt-current-project-dir)
    [[ -n $dir ]] || { print -u2 "mod: not inside a west project"; return 1 }
  else
    dir=$(vt-project-dir $1) || { print -u2 "mod: no cloned west project '$1'"; return 1 }
  fi
  cd -- $dir
}

# sample [[project/]name] - cd into a sample: a directory inside the samples
# folder at the root of any cloned west project. A name that more than one
# project has is listed, and project/name picks one. With no name given, cd to
# the samples folder of the project the current directory is in.
sample() {
  if [[ -z $1 ]]; then
    local proj
    proj=$(_vt-current-project-dir)
    if [[ -z $proj || ! -d $proj/samples ]]; then
      print -u2 "sample: not inside a west project with a samples folder"
      return 1
    fi
    cd -- $proj/samples
    return
  fi

  local want=$1 project="" line
  [[ $want == */* ]] && { project=${want%%/*}; want=${want#*/} }
  local -a matches
  for line in ${(f)"$(_vt-samples)"}; do
    [[ ${${line#* }:t} == $want ]] || continue
    [[ -z $project || ${line%% *} == $project ]] && matches+=($line)
  done

  if (( ! $#matches )); then
    print -u2 "sample: no sample '$1'"
    return 1
  fi
  if (( $#matches > 1 )); then
    print -u2 "sample: '$want' is in ${#matches} projects, give one as project/name:"
    for line in $matches; do print -u2 "  ${line%% *}/$want"; done
    return 1
  fi
  cd -- ${matches[1]#* }
}

# td - cd to the west topdir. ws - cd to the manifest repo (sdkz_workspace_priv),
# found by its role rather than its folder name.
td() { _vt-cd-under td "$(west topdir 2>/dev/null)" }
ws() { _vt-cd-under ws "$(west list -f '{abspath}' manifest 2>/dev/null)" }

# vtbuild - wrapper around `west build` for the C4.3 workspace.
#
#   vtbuild [--target|--sim] [--sdkc] [--debug|--release] [-p] [--export] [app] [-- cmake args]
#
# Board and shield follow the target/sim choice, matching what the container
# test suite builds (sdkz_docker tests/container/workspaces/C4.3/test_builds.py):
#
#   --target  vt_rt1160/mimxrt1166/cm7  shield c4p3      (default)
#   --sim     veethree_sim              shield c4p3_sim
#
# --sdkc adds the sdkc module's shield for the chosen one, sdkc_c4p3 or
# sdkc_c4p3_sim, named by prefixing the base shield so other bases (r3rt, t5rt,
# t7rt) follow along. sdkc's validateshields.cmake requires the base shield to
# come first in the list, so it is passed second.
#
# --debug / --release set -DCMAKE_BUILD_TYPE, debug being the default. -p is
# passed through as west's pristine flag, which is what you want when switching
# between target and sim in the same build directory.
#
# The app is a directory under the workspace's apps folder. With none given the
# current directory is built, so `vtbuild` on its own works from inside an app.
# Either way the build lands in the app's own directory, at <app>/build, unless
# -d says otherwise.
#
# --export copies the build's compile_commands.json to the root of the west
# workspace, where clangd finds it by walking up from whatever file is open -
# including sources in the modules and in zephyr itself.
#
# Unrecognised flags are handed to `west build`, and anything after `--` is
# handed to CMake, so the wrapper never blocks the underlying command.
vtbuild() {
  local board="vt_rt1160/mimxrt1166/cm7" shield="c4p3"
  local build_type="Debug"
  local build_dir="build"
  local app="" export_cc=0 build_dir_given=0 sdkc=0
  local -a west_args cmake_args

  while (( $# )); do
    case $1 in
      --target)       board="vt_rt1160/mimxrt1166/cm7"; shield="c4p3" ;;
      --sim)          board="veethree_sim";             shield="c4p3_sim" ;;
      --sdkc)         sdkc=1 ;;
      --debug)        build_type="Debug" ;;
      --release)      build_type="Release" ;;
      -p|--pristine)  west_args+=(-p) ;;
      --export)       export_cc=1 ;;
      -d|--build-dir) build_dir=$2; build_dir_given=1; west_args+=($1 $2); shift ;;
      -h|--help)
        print "usage: vtbuild [--target|--sim] [--sdkc] [--debug|--release] [-p] [--export] [app] [-- cmake args]"
        print "  app        directory under the workspace apps folder, default is the cwd"
        print "  --target   vt_rt1160/mimxrt1166/cm7, shield c4p3 (default)"
        print "  --sim      veethree_sim, shield c4p3_sim"
        print "  --sdkc     add the sdkc shield, sdkc_c4p3 or sdkc_c4p3_sim"
        print "  --debug    -DCMAKE_BUILD_TYPE=Debug (default)"
        print "  --release  -DCMAKE_BUILD_TYPE=Release"
        print "  -p         pristine build"
        print "  --export   copy compile_commands.json to the west workspace root"
        return 0
        ;;
      --)             shift; cmake_args+=("$@"); break ;;
      -*)             west_args+=($1) ;;
      *)              app=$1 ;;
    esac
    shift
  done

  # An app name resolves under the apps folder. A path that already exists is
  # taken as given, so `vtbuild ../someapp` and tab completed paths both work.
  local source=""
  if [[ -n $app ]]; then
    local apps
    apps=$(vt-apps-dir)
    if [[ -n $apps && -d $apps/$app ]]; then
      source=$apps/$app
    elif [[ -d $app ]]; then
      source=$app
    else
      print -u2 "vtbuild: no such app '$app'${apps:+ in $apps}"
      return 1
    fi
  fi

  # Build inside the app, so each app keeps its own build directory and its own
  # compile_commands.json rather than every build landing in whichever directory
  # vtbuild happened to be run from. With no app named the cwd is the app, and
  # west's own default puts build/ there already.
  if (( ! build_dir_given )) && [[ -n $source ]]; then
    build_dir=$source/build
    west_args+=(-d $build_dir)
  fi

  local -a cmd
  cmd=(west build -b $board --shield $shield)
  (( sdkc )) && cmd+=(--shield sdkc_$shield)
  cmd+=($west_args)
  [[ -n $source ]] && cmd+=(-s $source)
  cmd+=(-- -DCMAKE_BUILD_TYPE=$build_type $cmake_args)

  print -r -- "\$ ${(j: :)cmd}"
  $cmd || return $?

  (( export_cc )) || return 0

  local topdir
  topdir=$(west topdir 2>/dev/null)
  if [[ -z $topdir ]]; then
    print -u2 "vtbuild: --export needs a west workspace, and west topdir found none"
    return 1
  fi

  # A configure that fails never reaches the generate step, so the database is
  # absent rather than stale. Say which it is instead of failing on the copy.
  if [[ ! -f $build_dir/compile_commands.json ]]; then
    print -u2 "vtbuild: no $build_dir/compile_commands.json - cmake writes it at the end"
    print -u2 "         of a successful configure, so check the build output above"
    return 1
  fi

  cp $build_dir/compile_commands.json $topdir/compile_commands.json || return $?
  print "exported compile_commands.json -> $topdir/compile_commands.json"
}

# west-checkout-manifest-branches [project...] - put each project on a local
# branch named after its manifest revision, instead of the detached HEAD that
# `west update` leaves. Projects whose revision is not a branch on the remote
# (SHAs, tags, the manifest repo itself) are left detached.
#
# The branch is created at manifest-rev, so the working tree does not move. West
# fetches only manifest-rev and creates no origin/<branch> refs, so the remote
# branch is fetched into origin/<branch> and set as upstream, making plain
# git pull / git push work. A local branch that already exists is switched to as
# it stands, never reset. With no projects given, every active project is done.
west-checkout-manifest-branches() {
  west forall -c '
    rev=$WEST_PROJECT_REVISION
    if git ls-remote --exit-code --heads "$WEST_PROJECT_URL" "$rev" >/dev/null 2>&1; then
      git switch -q "$rev" 2>/dev/null || git switch -q -c "$rev" manifest-rev || exit 1
      git fetch -q "$WEST_PROJECT_URL" "$rev:refs/remotes/origin/$rev" \
        && git branch -q -u "origin/$rev"
      echo "$WEST_PROJECT_NAME: on $rev"
    else
      echo "$WEST_PROJECT_NAME: $rev is not a branch, left detached"
    fi' "$@"
}
