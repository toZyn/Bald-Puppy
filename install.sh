#!/bin/sh
# shellcheck disable=SC2015,SC2016
# Bald Puppy installer.
#
#   curl -fsSL https://raw.githubusercontent.com/toZyn/Bald-Puppy/main/install.sh | sh
#
# Detects the operating system, architecture, libc, package manager and
# privileges, installs the missing runtime pieces (LuaJIT, lua-cjson, libcurl,
# libunistring, Bash and the command line tools the agent calls), downloads the
# Bald Puppy sources and installs them with the repository Makefile.
#
# Everything lives inside functions and main runs on the last line, so a
# truncated download never executes a partial install.

set -eu

BP_REPO_DEFAULT="toZyn/Bald-Puppy"
BP_MARKER="# added by the Bald Puppy installer"

# ---------------------------------------------------------------- output ---

bp_init_colors() {
  if [ -z "${NO_COLOR:-}" ] && [ -t 1 ] && [ "${TERM:-dumb}" != "dumb" ]; then
    C_RESET=$(printf '\033[0m'); C_BOLD=$(printf '\033[1m'); C_DIM=$(printf '\033[2m')
    C_PINK=$(printf '\033[35m'); C_GREEN=$(printf '\033[32m'); C_YELLOW=$(printf '\033[33m')
    C_RED=$(printf '\033[31m')
  else
    C_RESET=''; C_BOLD=''; C_DIM=''; C_PINK=''; C_GREEN=''; C_YELLOW=''; C_RED=''
  fi
}

bp_say()  { printf '%s\n' "$*"; }
bp_step() { printf '%s==>%s %s%s%s\n' "$C_PINK" "$C_RESET" "$C_BOLD" "$*" "$C_RESET"; }
bp_ok()   { printf '  %s✓%s %s\n' "$C_GREEN" "$C_RESET" "$*"; }
bp_info() { printf '  %s·%s %s\n' "$C_DIM" "$C_RESET" "$*"; }
bp_warn() { printf '  %s!%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; }

bp_env_summary() {
  printf 'Detected environment:\n' >&2
  printf '  os=%s distro=%s arch=%s libc=%s pkg=%s\n' \
    "${OS:-?}" "${DISTRO:-?}" "${ARCH:-?}" "${LIBC:-?}" "${PKG:-none}" >&2
  printf '  privileges=%s container=%s ci=%s shell=%s\n' \
    "${PRIV:-?}" "${CONTAINER:-?}" "${CI_ENV:-?}" "${USER_SHELL:-?}" >&2
  printf '  prefix=%s version=%s\n' "${PREFIX:-?}" "${VERSION:-?}" >&2
}

bp_die() {
  [ -n "${OS:-}" ] || bp_detect
  printf '\n%serror:%s %s\n\n' "$C_RED" "$C_RESET" "$*" >&2
  bp_env_summary
  exit 1
}

bp_have() { command -v "$1" >/dev/null 2>&1; }

# Print a command the way a person would type it.
bp_quote_cmd() {
  _out=''
  for _a in "$@"; do
    case $_a in
      *[!A-Za-z0-9_./:=@%+-]*|'') _a="'$(printf '%s' "$_a" | sed "s/'/'\\\\''/g")'" ;;
    esac
    _out="$_out $_a"
  done
  printf '%s' "${_out# }"
}

# Run a command, or only print it with --dry-run.
bp_run() {
  if [ "$DRY_RUN" = 1 ]; then
    printf '  %s[dry-run]%s %s\n' "$C_DIM" "$C_RESET" "$(bp_quote_cmd "$@")"
    return 0
  fi
  "$@"
}

# Run a privileged command. Never uses sudo silently.
bp_root_run() {
  case $PRIV in
    root) bp_run "$@" ;;
    sudo)
      printf '  %ssudo%s %s\n' "$C_DIM" "$C_RESET" "$(bp_quote_cmd "$@")"
      bp_run sudo "$@"
      ;;
    *)
      bp_die "This step needs root privileges and neither root nor sudo is available: $(bp_quote_cmd "$@")"
      ;;
  esac
}

bp_cleanup() {
  if [ -n "${TMP:-}" ] && [ -d "$TMP" ]; then
    rm -rf "$TMP"
  fi
}

# ------------------------------------------------------------- arguments ---

bp_usage() {
  cat <<'EOF'
Bald Puppy installer

Usage:
  curl -fsSL https://raw.githubusercontent.com/toZyn/Bald-Puppy/main/install.sh | sh
  curl -fsSL https://raw.githubusercontent.com/toZyn/Bald-Puppy/main/install.sh | sh -s -- [options]
  sh install.sh [options]

Options:
  --version REF     Branch, tag or commit to install (default: main)
  --prefix DIR      Installation prefix (default: ~/.local, or /usr/local as root,
                    or $PREFIX on Termux). Binaries go to DIR/bin.
  --yes, -y         Non-interactive; never prompt
  --uninstall       Remove Bald Puppy installed in the prefix
  --dry-run         Show what would be done without changing anything
  --help, -h        Show this help

Environment overrides:
  BALD_PUPPY_VERSION   Same as --version
  BALD_PUPPY_PREFIX    Same as --prefix
  BALD_PUPPY_REPO      GitHub repository to download from (default: toZyn/Bald-Puppy)
  NO_COLOR             Disable colored output
EOF
}

bp_parse_args() {
  VERSION=${BALD_PUPPY_VERSION:-main}
  # Termux exports PREFIX for its own root; keep it before parsing overrides.
  TERMUX_PREFIX=${PREFIX:-}
  PREFIX=${BALD_PUPPY_PREFIX:-}
  REPO=${BALD_PUPPY_REPO:-$BP_REPO_DEFAULT}
  ASSUME_YES=0
  UNINSTALL=0
  DRY_RUN=0
  while [ $# -gt 0 ]; do
    case $1 in
      --version) [ $# -ge 2 ] || bp_die "--version needs a value"; VERSION=$2; shift 2 ;;
      --version=*) VERSION=${1#--version=}; shift ;;
      --prefix) [ $# -ge 2 ] || bp_die "--prefix needs a value"; PREFIX=$2; shift 2 ;;
      --prefix=*) PREFIX=${1#--prefix=}; shift ;;
      --yes|-y) ASSUME_YES=1; shift ;;
      --uninstall) UNINSTALL=1; shift ;;
      --dry-run) DRY_RUN=1; shift ;;
      --help|-h) bp_usage; exit 0 ;;
      *) bp_usage >&2; bp_detect; bp_die "Unknown option: $1" ;;
    esac
  done
  case $VERSION in
    ''|*..*|*[!A-Za-z0-9._/-]*) bp_die "Invalid version: $VERSION" ;;
  esac
}

# ------------------------------------------------------------- detection ---

# shellcheck disable=SC1091
bp_detect_os() {
  OS=unknown
  DISTRO=unknown
  _uname=$(uname -s 2>/dev/null || echo unknown)
  case $_uname in
    Linux)
      OS=linux
      if [ -n "${TERMUX_VERSION:-}" ] || [ -d /data/data/com.termux/files/usr ]; then
        OS=termux
        DISTRO=termux
      elif grep -qiE 'microsoft|wsl' /proc/version 2>/dev/null; then
        OS=wsl
      fi
      if [ "$OS" != termux ] && [ -r /etc/os-release ]; then
        DISTRO=$(. /etc/os-release 2>/dev/null && printf '%s' "${ID:-unknown}")
        DISTRO_LIKE=$(. /etc/os-release 2>/dev/null && printf '%s' "${ID_LIKE:-}")
      fi
      ;;
    Darwin) OS=macos; DISTRO=macos ;;
    MINGW*|MSYS*|CYGWIN*|Windows_NT)
      OS=windows
      ;;
    *) OS=$(printf '%s' "$_uname" | tr '[:upper:]' '[:lower:]') ;;
  esac
  DISTRO_LIKE=${DISTRO_LIKE:-}
}

bp_detect_arch() {
  case $(uname -m 2>/dev/null || echo unknown) in
    x86_64|amd64) ARCH=x86_64 ;;
    aarch64|arm64) ARCH=arm64 ;;
    armv7*|armv6*|armhf|arm) ARCH=armv7 ;;
    *) ARCH=$(uname -m 2>/dev/null || echo unknown) ;;
  esac
}

bp_detect_libc() {
  LIBC=n/a
  [ "$OS" = macos ] || [ "$OS" = windows ] && return 0
  if [ "$OS" = termux ]; then LIBC=bionic; return 0; fi
  if ls /lib/ld-musl-* >/dev/null 2>&1 || { bp_have ldd && ldd --version 2>&1 | grep -qi musl; }; then
    LIBC=musl
  elif bp_have getconf && getconf GNU_LIBC_VERSION >/dev/null 2>&1; then
    LIBC=glibc
  elif bp_have ldd && ldd --version 2>&1 | grep -qiE 'gnu|glibc'; then
    LIBC=glibc
  elif ls /lib/*/libc.so.6 /lib/libc.so.6 /usr/lib/libc.so.6 >/dev/null 2>&1; then
    LIBC=glibc
  else
    LIBC=unknown
  fi
}

bp_detect_pkg() {
  PKG=none
  if [ "$OS" = termux ] && bp_have pkg; then PKG=pkg; return 0; fi
  if [ "$OS" = macos ]; then
    if bp_have brew; then PKG=brew; fi
    return 0
  fi
  for _p in apt-get dnf yum pacman apk zypper; do
    if bp_have "$_p"; then
      case $_p in apt-get) PKG=apt ;; *) PKG=$_p ;; esac
      return 0
    fi
  done
  if bp_have brew; then PKG=brew; fi
}

bp_detect_priv() {
  if [ "$(id -u)" = 0 ]; then
    PRIV=root
  elif bp_have sudo && { sudo -n true 2>/dev/null || { [ -t 1 ] && (exec 3</dev/tty) 2>/dev/null; }; }; then
    # sudo is usable when it needs no password or a terminal can ask for one.
    PRIV=sudo
  else
    PRIV=user
  fi
}

bp_detect_container() {
  CONTAINER=no
  if [ -f /.dockerenv ] || [ -f /run/.containerenv ]; then
    CONTAINER=yes
  elif grep -qaE '(docker|lxc|containerd|kubepods|podman|libpod)' /proc/1/cgroup 2>/dev/null; then
    CONTAINER=yes
  elif [ -n "${container:-}" ]; then
    CONTAINER=yes
  fi
  CI_ENV=no
  if [ -n "${CI:-}" ] || [ -n "${GITHUB_ACTIONS:-}" ] || [ -n "${GITLAB_CI:-}" ]; then
    CI_ENV=yes
  fi
}

bp_detect() {
  bp_detect_os
  bp_detect_arch
  bp_detect_libc
  bp_detect_pkg
  bp_detect_priv
  bp_detect_container
  USER_SHELL=$(basename "${SHELL:-sh}")
  if [ -z "$PREFIX" ]; then
    if [ "$OS" = termux ] && [ -n "$TERMUX_PREFIX" ]; then
      PREFIX=$TERMUX_PREFIX
    elif [ "$PRIV" = root ] && [ "$OS" != termux ]; then
      PREFIX=/usr/local
    else
      PREFIX=${HOME:?HOME is not set}/.local
    fi
  fi
  case $PREFIX in
    /*) ;;
    *) PREFIX=$(pwd)/$PREFIX ;;
  esac
  PREFIX=${PREFIX%/}
  BINDIR=$PREFIX/bin
  LIBDIR=$PREFIX/lib/pi-lua
}

bp_print_detection() {
  bp_step "Detecting environment"
  bp_info "OS: $OS ($DISTRO)   arch: $ARCH   libc: $LIBC"
  bp_info "package manager: $PKG   privileges: $PRIV   container: $CONTAINER   CI: $CI_ENV"
  bp_info "prefix: $PREFIX   version: $VERSION"
}

bp_check_supported() {
  case $OS in
    windows)
      bp_say ""
      bp_say "Bald Puppy is a Linux terminal agent and does not run natively on Windows."
      bp_say "Install it inside WSL instead:"
      bp_say ""
      bp_say "  1. In PowerShell as administrator:  wsl --install"
      bp_say "  2. Open the Ubuntu (WSL) terminal and run:"
      bp_say "     curl -fsSL https://raw.githubusercontent.com/$REPO/main/install.sh | sh"
      bp_say ""
      exit 1
      ;;
    linux|wsl|termux|macos) ;;
    *) bp_die "Unsupported operating system: $OS" ;;
  esac
  case $ARCH in
    x86_64|arm64|armv7) ;;
    *) bp_warn "Architecture $ARCH is not tested; continuing anyway." ;;
  esac
}

# ---------------------------------------------------------- dependencies ---

# Sets PKGS to the list of packages for the detected package manager.
bp_packages_for() {
  PKGS=''
  case $PKG in
    apt)
      _curl=libcurl4
      if [ "$DISTRO" = debian ]; then
        # shellcheck disable=SC1091
      _dv=$(. /etc/os-release 2>/dev/null && printf '%s' "${VERSION_ID:-0}")
        case $_dv in ''|*[!0-9]*) _dv=0 ;; esac
        [ "$_dv" -ge 13 ] && _curl=libcurl4t64
      fi
      PKGS="luajit lua-cjson $_curl libunistring5 bash coreutils ripgrep util-linux findutils ca-certificates curl tar gzip"
      ;;
    apk)
      PKGS="luajit lua5.1-cjson libcurl libunistring bash coreutils ripgrep util-linux findutils ca-certificates curl tar gzip"
      ;;
    dnf|yum)
      PKGS="luajit libcurl libunistring bash coreutils ripgrep util-linux findutils ca-certificates curl tar gzip"
      ;;
    pacman)
      PKGS="luajit curl libunistring bash coreutils ripgrep util-linux findutils ca-certificates tar gzip"
      ;;
    zypper)
      PKGS="luajit libcurl4 libunistring bash coreutils ripgrep util-linux findutils ca-certificates curl tar gzip"
      ;;
    pkg)
      PKGS="luajit libcurl libunistring bash coreutils ripgrep util-linux findutils ca-certificates curl tar gzip"
      ;;
    brew)
      PKGS="luajit ripgrep"
      ;;
  esac
}

bp_pkg_installed() {
  case $PKG in
    apt) dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q 'install ok installed' ;;
    apk) apk info -e "$1" >/dev/null 2>&1 ;;
    dnf|yum) rpm -q "$1" >/dev/null 2>&1 ;;
    pacman) pacman -Q "$1" >/dev/null 2>&1 ;;
    zypper) rpm -q "$1" >/dev/null 2>&1 ;;
    pkg) dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q 'install ok installed' ;;
    brew) brew list --formula "$1" >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}

bp_pkg_install() {
  # $@ = packages
  [ $# -gt 0 ] || return 0
  case $PKG in
    apt)
      bp_root_run env DEBIAN_FRONTEND=noninteractive apt-get update -qq
      bp_root_run env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends "$@"
      ;;
    pkg)
      for _pkg in "$@"; do
        bp_run pkg install -y "$_pkg" || bp_warn "Could not install $_pkg with pkg."
      done
      ;;
    apk) bp_root_run apk add --no-cache "$@" ;;
    dnf|yum)
      for _pkg in "$@"; do
        bp_root_run "$PKG" install -y -q "$_pkg" || bp_warn "Could not install $_pkg with $PKG."
      done
      ;;
    pacman|zypper)
      for _pkg in "$@"; do
        if [ "$PKG" = pacman ]; then
          bp_root_run pacman -S --needed --noconfirm "$_pkg" || bp_warn "Could not install $_pkg with pacman."
        else
          bp_root_run zypper --non-interactive install "$_pkg" || bp_warn "Could not install $_pkg with zypper."
        fi
      done
      ;;
    brew) bp_run brew install "$@" ;;
    *) bp_die "No supported package manager found to install: $*" ;;
  esac
}

# True when LuaJIT can load cjson.safe and libcurl.
bp_runtime_ok() {
  bp_have luajit || return 1
  bp_have bash || return 1
  if luajit -e 'require("cjson.safe")' >/dev/null 2>&1; then
    :
  elif [ -n "${LIBDIR:-}" ] && [ -d "$LIBDIR/rocks" ]; then
    LUA_CPATH="$LIBDIR/rocks/lib/lua/5.1/?.so;$LIBDIR/rocks/lib64/lua/5.1/?.so;$LIBDIR/rocks/lib/lua/5.1/?.dylib;${LUA_CPATH:-;}" \
      luajit -e 'require("cjson.safe")' >/dev/null 2>&1 || return 1
  else
    return 1
  fi
  luajit -e 'local ffi=require("ffi"); for _,n in ipairs({"libcurl.so.4","libcurl.so","curl","libcurl.4.dylib","libcurl.dylib"}) do if pcall(ffi.load,n) then os.exit(0) end end; os.exit(1)' >/dev/null 2>&1
}

bp_install_deps() {
  bp_step "Checking runtime dependencies"
  bp_packages_for
  MISSING=''
  if [ -n "$PKGS" ]; then
    for _p in $PKGS; do
      bp_pkg_installed "$_p" || MISSING="$MISSING $_p"
    done
  fi
  MISSING=${MISSING# }

  if bp_runtime_ok && [ -z "$MISSING" ]; then
    bp_ok "LuaJIT, lua-cjson, libcurl and Bash are ready"
    return 0
  fi

  if [ -n "$MISSING" ]; then
    bp_info "missing packages: $MISSING"
    if [ "$PKG" = none ]; then
      bp_die "No supported package manager found. Install these manually: LuaJIT, lua-cjson, libcurl, libunistring, bash, ripgrep."
    fi
    if [ "$PRIV" = user ] && [ "$PKG" != brew ] && [ "$PKG" != pkg ]; then
      bp_die "Installing packages needs root or sudo. Run as root: $PKG install $MISSING"
    fi
    # shellcheck disable=SC2086
    bp_pkg_install $MISSING || bp_warn "The package manager reported an error; checking the runtime anyway."
  fi

  if [ "$DRY_RUN" = 1 ]; then
    bp_info "skipping runtime check in dry-run"
    return 0
  fi

  if bp_runtime_ok; then
    bp_ok "Runtime dependencies installed"
    return 0
  fi

  # Fallback: build lua-cjson with LuaRocks into the prefix.
  bp_info "lua-cjson is not loadable by LuaJIT; trying LuaRocks"
  bp_install_cjson_rocks
  bp_runtime_ok || bp_die "LuaJIT still cannot load cjson.safe and libcurl after installing dependencies."
  bp_ok "Runtime dependencies installed"
}

bp_install_cjson_rocks() {
  if ! bp_have luarocks; then
    case $PKG in
      apt) bp_root_run env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq luarocks build-essential libluajit-5.1-dev || true ;;
      apk) bp_root_run apk add --no-cache luarocks build-base luajit-dev || true ;;
      dnf|yum) bp_root_run "$PKG" install -y luarocks gcc make luajit-devel || true ;;
      pacman) bp_root_run pacman -S --needed --noconfirm luarocks base-devel || true ;;
      zypper) bp_root_run zypper --non-interactive install luarocks gcc make || true ;;
      pkg) bp_run pkg install -y luarocks clang || true ;;
      brew) bp_run brew install luarocks || true ;;
    esac
  fi
  bp_have luarocks || bp_die "LuaRocks is required to build lua-cjson but could not be installed."
  bp_run mkdir -p "$LIBDIR/rocks"
  bp_run luarocks --lua-version=5.1 --tree="$LIBDIR/rocks" install lua-cjson || bp_die "LuaRocks could not build lua-cjson."
}

# LuaRocks puts compiled modules under lib/ or lib64/ depending on the distro.
# The Makefile launcher only adds rocks/lib, so copy lib64 modules into lib.
bp_normalize_rocks() {
  [ -d "$LIBDIR/rocks/lib64/lua/5.1" ] || return 0
  if [ -L "$LIBDIR/rocks/lib" ]; then
    return 0
  fi
  bp_run mkdir -p "$LIBDIR/rocks/lib/lua/5.1"
  for _so in "$LIBDIR"/rocks/lib64/lua/5.1/*.so; do
    [ -e "$_so" ] || continue
    bp_run cp "$_so" "$LIBDIR/rocks/lib/lua/5.1/"
  done
}

# ---------------------------------------------------------------- source ---

bp_download() {
  _url=$1; _dest=$2
  if bp_have curl; then
    curl -fsSL --retry 3 -o "$_dest" "$_url"
  elif bp_have wget; then
    wget -q -O "$_dest" "$_url"
  else
    bp_die "curl or wget is required to download Bald Puppy."
  fi
}

bp_fetch_source() {
  bp_step "Downloading Bald Puppy ($VERSION)"
  SRC=$TMP/src
  mkdir -p "$SRC"
  if [ -n "${BALD_PUPPY_SOURCE_DIR:-}" ]; then
    bp_info "using local sources from BALD_PUPPY_SOURCE_DIR"
    [ -f "$BALD_PUPPY_SOURCE_DIR/Makefile" ] || bp_die "BALD_PUPPY_SOURCE_DIR does not look like a Bald Puppy checkout."
    cp -R "$BALD_PUPPY_SOURCE_DIR/." "$SRC/"
    return 0
  fi
  _url="https://codeload.github.com/$REPO/tar.gz/$VERSION"
  if [ "$DRY_RUN" = 1 ]; then
    printf '  %s[dry-run]%s download %s\n' "$C_DIM" "$C_RESET" "$_url"
    return 0
  fi
  bp_download "$_url" "$TMP/src.tar.gz" || bp_die "Could not download $_url. Check the version '$VERSION' and your network."
  tar -xzf "$TMP/src.tar.gz" -C "$SRC" --strip-components=1 || bp_die "Could not extract the downloaded archive."
  [ -f "$SRC/Makefile" ] && [ -f "$SRC/src/pi.lua" ] || bp_die "The downloaded archive does not look like Bald Puppy."
  bp_ok "Sources downloaded"
}

bp_previous_version() {
  PREV=''
  if [ -f "$LIBDIR/.bald-puppy-version" ]; then
    PREV=$(cat "$LIBDIR/.bald-puppy-version" 2>/dev/null || true)
  fi
}

# --------------------------------------------------------------- install ---

bp_need_make() {
  bp_have make && return 0
  bp_info "make is missing; installing it"
  case $PKG in
    apt) bp_root_run env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq make ;;
    pkg) bp_run pkg install -y make ;;
    apk) bp_root_run apk add --no-cache make ;;
    dnf|yum) bp_root_run "$PKG" install -y make ;;
    pacman) bp_root_run pacman -S --needed --noconfirm make ;;
    zypper) bp_root_run zypper --non-interactive install make ;;
    brew) bp_run brew install make ;;
    *) bp_die "make is required. Install make and run the installer again." ;;
  esac
  [ "$DRY_RUN" = 1 ] || bp_have make || bp_die "make could not be installed."
}

bp_can_write_prefix() {
  if [ -d "$BINDIR" ]; then [ -w "$BINDIR" ]; return $?; fi
  _d=$PREFIX
  while [ ! -d "$_d" ] && [ "$_d" != / ]; do _d=$(dirname "$_d"); done
  [ -w "$_d" ]
}

bp_install_files() {
  bp_previous_version
  if [ -n "$PREV" ]; then
    bp_step "Updating Bald Puppy ($PREV -> $VERSION)"
  elif [ -x "$BINDIR/bald-puppy" ]; then
    bp_step "Reinstalling Bald Puppy"
  else
    bp_step "Installing Bald Puppy into $PREFIX"
  fi
  bp_need_make
  bp_normalize_rocks
  _shell=$(command -v sh || echo /bin/sh)

  if bp_can_write_prefix; then
    bp_run mkdir -p "$BINDIR" "$LIBDIR"
    if [ "$DRY_RUN" = 1 ]; then
      printf '  %s[dry-run]%s make -C <sources> install PREFIX=%s\n' "$C_DIM" "$C_RESET" "$PREFIX"
    else
      make -C "$SRC" install PREFIX="$PREFIX" SHELL_PATH="$_shell" >/dev/null || bp_die "make install failed."
      printf '%s\n' "$VERSION" > "$LIBDIR/.bald-puppy-version"
    fi
  else
    bp_info "$PREFIX is not writable by this user; using elevated privileges"
    bp_root_run mkdir -p "$BINDIR" "$LIBDIR"
    if [ "$DRY_RUN" = 1 ]; then
      printf '  %s[dry-run]%s make -C <sources> install PREFIX=%s\n' "$C_DIM" "$C_RESET" "$PREFIX"
    else
      bp_root_run make -C "$SRC" install PREFIX="$PREFIX" SHELL_PATH="$_shell" >/dev/null || bp_die "make install failed."
      if [ "$PRIV" = root ]; then
        printf '%s\n' "$VERSION" > "$LIBDIR/.bald-puppy-version"
      else
        printf '%s\n' "$VERSION" | sudo tee "$LIBDIR/.bald-puppy-version" >/dev/null
      fi
    fi
  fi
  [ "$DRY_RUN" = 1 ] || bp_ok "Installed $BINDIR/bald-puppy"
}

# ------------------------------------------------------------------ PATH ---

bp_path_contains() {
  case ":$PATH:" in *":$1:"*) return 0 ;; esac
  return 1
}

bp_add_line() {
  # $1 file, $2 line
  _f=$1
  if [ -f "$_f" ] && grep -qF "$BP_MARKER" "$_f" 2>/dev/null; then
    bp_info "$_f already adds $BINDIR to PATH"
    return 0
  fi
  if [ "$DRY_RUN" = 1 ]; then
    printf '  %s[dry-run]%s add %s to PATH in %s\n' "$C_DIM" "$C_RESET" "$BINDIR" "$_f"
    return 0
  fi
  mkdir -p "$(dirname "$_f")"
  printf '\n%s\nexport PATH="%s:$PATH"\n' "$BP_MARKER" "$BINDIR" >> "$_f"
  PATH_CHANGED=1
  bp_info "added $BINDIR to PATH in $_f"
}

bp_setup_path() {
  PATH_CHANGED=0
  bp_step "Checking PATH"
  if bp_path_contains "$BINDIR"; then
    bp_ok "$BINDIR is already on PATH"
    return 0
  fi
  # System prefixes are normally on PATH already; still record the hint.
  _home=${HOME:-}
  [ -n "$_home" ] || { bp_warn "HOME is not set; add $BINDIR to PATH yourself."; return 0; }

  bp_add_line "$_home/.profile" ""
  if [ -f "$_home/.bashrc" ] || [ "$USER_SHELL" = bash ] || bp_have bash; then
    bp_add_line "$_home/.bashrc" ""
  fi
  if [ -f "$_home/.zshrc" ] || [ "$USER_SHELL" = zsh ] || bp_have zsh; then
    bp_add_line "$_home/.zshrc" ""
  fi
  if [ "$USER_SHELL" = fish ] || bp_have fish || [ -d "$_home/.config/fish" ]; then
    _ff="$_home/.config/fish/conf.d/bald-puppy.fish"
    if [ -f "$_ff" ] && grep -qF "$BINDIR" "$_ff" 2>/dev/null; then
      :
    elif [ "$DRY_RUN" = 1 ]; then
      printf '  %s[dry-run]%s add %s to PATH in %s\n' "$C_DIM" "$C_RESET" "$BINDIR" "$_ff"
    else
      mkdir -p "$(dirname "$_ff")"
      printf '%s\nfish_add_path "%s"\n' "$BP_MARKER" "$BINDIR" > "$_ff"
      PATH_CHANGED=1
      bp_info "added $BINDIR to PATH in $_ff"
    fi
  fi
  PATH="$BINDIR:$PATH"
  export PATH
}

# ------------------------------------------------------------- uninstall ---

bp_remove_path_lines() {
  _f=$1
  [ -f "$_f" ] || return 0
  grep -qF "$BP_MARKER" "$_f" 2>/dev/null || return 0
  if [ "$DRY_RUN" = 1 ]; then
    printf '  %s[dry-run]%s remove PATH lines from %s\n' "$C_DIM" "$C_RESET" "$_f"
    return 0
  fi
  _tmpf="$TMP/rc"
  awk -v marker="$BP_MARKER" '
    $0 == marker { skip = 1; next }
    skip == 1 { skip = 0; if ($0 ~ /^export PATH=/) next }
    { print }
  ' "$_f" > "$_tmpf"
  cat "$_tmpf" > "$_f"
  bp_info "removed PATH lines from $_f"
}

bp_confirm() {
  [ "$ASSUME_YES" = 1 ] && return 0
  [ "$DRY_RUN" = 1 ] && return 0
  # curl | sh leaves stdin as the script, so only prompt through the terminal.
  if (exec 3</dev/tty) 2>/dev/null && [ -t 1 ]; then
    if [ "$UNINSTALL" = 1 ]; then
      printf 'Remove Bald Puppy from %s? [y/N] ' "$PREFIX" > /dev/tty
    else
      printf 'Install Bald Puppy %s into %s? [Y/n] ' "$VERSION" "$PREFIX" > /dev/tty
    fi
    _ans=''
    IFS= read -r _ans < /dev/tty || _ans=''
    case $_ans in
      y|Y|yes|YES) return 0 ;;
      '') [ "$UNINSTALL" = 1 ] && { bp_say "Cancelled."; exit 0; }; return 0 ;;
      *) bp_say "Cancelled."; exit 0 ;;
    esac
  fi
  return 0
}

bp_uninstall() {
  bp_step "Uninstalling Bald Puppy from $PREFIX"
  if [ ! -e "$BINDIR/bald-puppy" ] && [ ! -e "$BINDIR/pi-lua" ] && [ ! -d "$LIBDIR" ]; then
    bp_info "Nothing installed in $PREFIX."
  fi
  if bp_can_write_prefix || [ ! -e "$LIBDIR" ]; then
    bp_run rm -f "$BINDIR/pi-lua" "$BINDIR/bald-puppy"
    bp_run rm -rf "$LIBDIR"
  else
    bp_root_run rm -f "$BINDIR/pi-lua" "$BINDIR/bald-puppy"
    bp_root_run rm -rf "$LIBDIR"
  fi
  _home=${HOME:-}
  if [ -n "$_home" ]; then
    bp_remove_path_lines "$_home/.profile"
    bp_remove_path_lines "$_home/.bashrc"
    bp_remove_path_lines "$_home/.zshrc"
    if [ -f "$_home/.config/fish/conf.d/bald-puppy.fish" ]; then
      bp_run rm -f "$_home/.config/fish/conf.d/bald-puppy.fish"
      bp_info "removed $_home/.config/fish/conf.d/bald-puppy.fish"
    fi
  fi
  bp_ok "Bald Puppy removed. Your settings in ~/.pi-lua and ~/.pi-lua-auth were kept."
}

# ---------------------------------------------------------------- finish ---

bp_verify() {
  [ "$DRY_RUN" = 1 ] && return 0
  bp_step "Verifying"
  [ -x "$BINDIR/bald-puppy" ] || bp_die "The launcher $BINDIR/bald-puppy was not created."
  if "$BINDIR/bald-puppy" --help >/dev/null 2>&1; then
    bp_ok "bald-puppy --help runs"
  else
    "$BINDIR/bald-puppy" --help || true
    bp_die "bald-puppy was installed but failed to start."
  fi
}

bp_finish() {
  bp_say ""
  if [ "$DRY_RUN" = 1 ]; then
    bp_say "${C_BOLD}Dry run finished. Nothing was changed.${C_RESET}"
    return 0
  fi
  printf '%s🐶 Bald Puppy is ready.%s\n' "$C_BOLD" "$C_RESET"
  bp_say ""
  if [ "${PATH_CHANGED:-0}" = 1 ]; then
    bp_say "Open a new terminal, or run:  export PATH=\"$BINDIR:\$PATH\""
  fi
  bp_say "Start it from your project directory:"
  bp_say ""
  bp_say "  bald-puppy"
  bp_say ""
  bp_say "Then type /login or /connect to choose a model provider and enter its API key."
  bp_say "No key is needed to open the terminal; a local model works with /model ollama/qwen."
  bp_say "Run bald-puppy --help to see the options."
}

# ------------------------------------------------------------------ main ---

main() {
  bp_init_colors
  bp_parse_args "$@"

  TMP=$(mktemp -d 2>/dev/null || mktemp -d -t bald-puppy)
  trap 'bp_cleanup' EXIT
  trap 'bp_cleanup; exit 130' INT
  trap 'bp_cleanup; exit 143' TERM

  bp_detect
  bp_print_detection
  bp_check_supported

  bp_confirm

  if [ "$UNINSTALL" = 1 ]; then
    bp_uninstall
    exit 0
  fi

  bp_install_deps
  bp_fetch_source
  bp_install_files
  bp_setup_path
  bp_verify
  bp_finish
}

main "$@"
