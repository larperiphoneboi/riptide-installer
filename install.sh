#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'

# Riptide terminal palette — muted and flat, no neon.
DIM='\033[2m'; BOLD='\033[1m'; NC='\033[0m'
ACCENT='\033[38;5;110m'   # steel blue — the Riptide accent
OKC='\033[38;5;114m'      # soft green
BADC='\033[38;5;203m'     # soft red
WARNC='\033[38;5;179m'    # soft amber
GREEN="$OKC"; RED="$BADC"; YELLOW="$WARNC"; CYAN="$ACCENT"; MAGENTA="$ACCENT"; BLUE="$ACCENT"
# Status marks — deliberately not the usual check/cross/arrow trio.
CHECK="${OKC}✓${NC}"; CROSS="${BADC}✕${NC}"; INFO="${DIM}›${NC}"; WARN="${WARNC}!${NC}"
GUT='  '                   # every line shares this left gutter
RULE_W=52                  # hairline width

RIPTIDE_VERSION="1.0.72"
# What this is: the Riptide app bundle (the editor GUI plus the executor
# dylib), zipped. It is attached to a release in this same public installer
# repo, so the download needs no account and no token — unlike the executor's
# own repository, which is private and therefore cannot serve the payload.
# The zip is verified before anything is installed: against the md5 pinned
# below once publish.sh has stamped one, and otherwise against the sha256 the
# release itself publishes for this asset (see asset_digest).
#
# RIPTIDE_VERSION, PAYLOAD_URL and PAYLOAD_MD5 are written by publish.sh after
# it builds the zip — the asset's hash cannot be known before it exists, and
# every release rotates the secrets that end up in the dylib, so hand-editing
# them guarantees they describe the previous release. Until that happens
# PAYLOAD_MD5 carries the sentinel below, and the hash is read from the
# release's own sha256 (see asset_digest) instead of being skipped.
PAYLOAD_URL="https://github.com/larperiphoneboi/riptide-installer/releases/download/v1.0.72/Riptide-1.0.72.zip"
PAYLOAD_MD5="ac6e3a2fb0e49366a6a5e47f2fbdc892"
RBX_VERSION="version-b1d67a8b6a484cff"
RBX_PLAYER="0.749.0.7491426"
RBX_URL="https://setup.rbxcdn.com/mac/${RBX_VERSION}-RobloxPlayer.zip"
RBX_MD5="1b2591dac47736629e7f71168b388fdc"
INSTALLER_URL="https://raw.githubusercontent.com/larperiphoneboi/riptide-installer/main/install.sh"

if [ -w "/Applications" ]; then
  APP_DIR="/Applications"
else
  APP_DIR="$HOME/Applications"
fi

# A hairline. Built with printf + tr rather than a character-append loop:
# bash mangles multi-byte box-drawing characters when it grows a string, so we
# let printf lay down the width and tr swap the glyph.
rule() {
  local n="${1:-${RULE_W:-52}}"
  printf "%${n}s" "" | tr ' ' '─'
}

# A section is a title with a hairline under it — no arrows, no boxes.
section() {
  echo
  echo -e "${GUT}${ACCENT}${1}${NC}"
  echo -e "${GUT}${DIM}$(rule)${NC}"
}

run_step() {
  local msg="$1"; shift
  echo -ne "${GUT}${DIM}·${NC} ${msg}\r"
  if "$@"; then
    printf "\r\033[K${GUT}${OKC}✓${NC} ${msg}\n"
  else
    printf "\r\033[K${GUT}${BADC}✕${NC} ${msg}\n"
    exit 1
  fi
}

verify_md5() {
  local got
  got="$(/sbin/md5 -q "$1" 2>/dev/null || md5 -q "$1")"
  [ "$got" = "$2" ] || { echo -e "${GUT}${BADC}✕${NC} $3 failed the md5 check (got $got, expected $2)"; exit 1; }
}
export -f verify_md5

# GitHub publishes a sha256 for every release asset. The zip's md5 can only be
# known once the zip exists, so an installer pushed ahead of its release - or
# rebuilt and re-uploaded under the same tag - resolves the hash from the
# release itself instead of demanding a re-push of this file. The pinned md5 is
# preferred whenever publish.sh has stamped one.
asset_digest() {
  local url="$1" api asset
  api="$(printf '%s' "$url" | sed -nE 's#^https://github\.com/([^/]+/[^/]+)/releases/download/([^/]+)/.*#https://api.github.com/repos/\1/releases/tags/\2#p')"
  asset="${url##*/}"
  { [ -n "$api" ] && [ -n "$asset" ]; } || return 1
  # A tag can carry several assets (v1.0.47 carries one per Roblox build), so
  # the digest has to come from the object whose name matches this asset, not
  # from the first digest in the response. The API pretty-prints, so the name
  # and the digest are on different lines: arm on the matching name and take the
  # first sha256 after it. A compact response puts both on one line and the same
  # two rules still fire in order.
  curl -fsSL --max-time 20 -H 'Accept: application/vnd.github+json' "$api" 2>/dev/null \
    | awk -v a="$asset" '
        {
          if (!hit) {
            at = index($0, "\"" a "\"")
            if (!at) next
            hit = 1
            line = substr($0, at)
          } else line = $0
          if (match(line, /sha256:[0-9a-f]+/)) {
            print substr(line, RSTART + 7, RLENGTH - 7)
            exit
          }
        }
      '
}
export -f asset_digest

verify_payload() {
  local file="$1" url="$2" pinned="$3" digest got
  if [ "$pinned" != "unpublished" ]; then
    verify_md5 "$file" "$pinned" "Riptide"
    return
  fi
  digest="$(asset_digest "$url")"
  if [ -z "$digest" ]; then
    echo "  ✕ Riptide has no pinned checksum, and no asset digest could be read for"
    echo "    $(printf '%s' "$url" | sed -E 's#^https://github.com/##')."
    echo "    Either the release has no asset by that name yet, or api.github.com"
    echo "    did not answer (it rate-limits anonymous calls). Riptide was not installed."
    exit 1
  fi
  got="$(shasum -a 256 "$file" | awk '{print $1}')"
  [ "$got" = "$digest" ] || { echo "  ✕ Riptide failed the sha256 check (got $got, expected $digest)"; exit 1; }
}
export -f verify_payload

# Everything from here down removes the user's Roblox and Riptide before it
# touches PAYLOAD_URL, so a release that is missing, renamed or rate-limited
# used to cost them their install and a 140 MB re-download before refusing.
# Check the payload is actually there - and that its hash can be resolved -
# while nothing has been touched yet.
preflight_payload() {
  local code
  code="$(curl -sIL -o /dev/null -w '%{http_code}' --max-time 20 "$PAYLOAD_URL" 2>/dev/null || true)"
  if [ "$code" != "200" ]; then
    echo "  ✕ Riptide $RIPTIDE_VERSION is not downloadable yet (HTTP ${code:-none})."
    echo "    Nothing was changed. The release asset is missing at:"
    echo "    $PAYLOAD_URL"
    exit 1
  fi
  if [ "$PAYLOAD_MD5" = "unpublished" ] && [ -z "$(asset_digest "$PAYLOAD_URL")" ]; then
    echo "  ✕ The release published no checksum for its asset, so the download"
    echo "    could not be verified. Nothing was changed."
    exit 1
  fi
}
export -f preflight_payload

LICENCE_DIR="$HOME/Library/Application Support/Riptide"
LICENCE_FILE="$LICENCE_DIR/license"
LICENCE_API="${RIPTIDE_LICENSE_API:-https://riptide-account.theeuntra.workers.dev}"

# The machine id the app will present: IOPlatformUUID salted and hashed, the
# same recipe as license.rs. A key is bound to this, not to the install.
machine_hwid() {
  local uuid
  uuid="$(ioreg -rd1 -c IOPlatformExpertDevice | awk -F'"' '/IOPlatformUUID/{print $4}')"
  [ -n "$uuid" ] || uuid="unknown-machine"
  printf 'riptide-hwid-v1:%s' "$uuid" | shasum -a 256 | awk '{print $1}'
}

# The local development key: accepted as typed, at the prompt, with no call to
# the account Worker and no RPD shape test. Frozen tr rather than ${KEY,,}
# because macOS ships bash 3.2.
DEV_KEY="devlolsecretkey"
is_dev_key() {
  [ "$(printf '%s' "$1" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')" = "$DEV_KEY" ]
}

# RPD xxxx xxxx xxxx xxxx, in any case, with or without dashes. I/L/O/U are not
# in the alphabet and are mapped to the characters they look like.
normalise_key() {
  local raw compact fixed
  raw="$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]' | tr -cd '0-9A-Z')"
  case "$raw" in RPD*) ;; *) echo ""; return ;; esac
  compact="${raw#RPD}"
  [ "${#compact}" -eq 16 ] || { echo ""; return; }
  fixed="$(printf '%s' "$compact" | sed -e 's/I/1/g' -e 's/L/1/g' -e 's/O/0/g' -e 's/U/V/g')"
  printf 'RPD-%s-%s-%s-%s' \
    "${fixed:0:4}" "${fixed:4:4}" "${fixed:8:4}" "${fixed:12:4}"
}

licence_status() {
  local key="$1" hwid="$2" body status
  body="$(curl -fsS --max-time 20 -X POST "$LICENCE_API/validate" \
    -H 'content-type: application/json' \
    -d "{\"key\":\"$key\",\"hwid\":\"$hwid\",\"version\":\"$RIPTIDE_VERSION\"}" 2>/dev/null)" || {
    echo "offline"; return
  }
  status="$(printf '%s' "$body" | sed -n 's/.*"status":"\([a-z_]*\)".*/\1/p')"
  echo "${status:-unknown}"
}

save_licence() {
  umask 077
  mkdir -p "$LICENCE_DIR"
  printf '%s' "$1" > "$LICENCE_FILE"
  umask 022
}

banner() {
  clear
  echo
  echo -e "${GUT}${BOLD}${ACCENT}R I P T I D E${NC}  ${DIM}v${RIPTIDE_VERSION}${NC}"
  echo -e "${GUT}${DIM}$(rule)${NC}"
  echo
  echo -e "${GUT}${ACCENT}The newest macOS premium executor${NC}"
  echo -e "${GUT}${DIM}built for macOS, nothing else${NC}"
  echo -e "${GUT}${DIM}not affiliated with Roblox · educational proof of concept${NC}"
  echo
}

surf_report() {
  echo
  echo -e "${GUT}${OKC}✓${NC} ${BOLD}Riptide ${RIPTIDE_VERSION} installed${NC}"
  echo -e "${GUT}${DIM}$(rule)${NC}"
  echo -e "${GUT}${DIM}version${NC}   ${BOLD}$RIPTIDE_VERSION${NC}"
  echo -e "${GUT}${DIM}installed${NC} $APP_DIR/Riptide.app"
  echo -e "${GUT}${DIM}roblox${NC}    ${BOLD}${RBX_PLAYER}${NC} ${DIM}· latest supported${NC}"
  echo
}

do_uninstall() {
  banner
  section "Uninstalling Riptide"
  killall -9 RobloxCrashHandler RobloxMenuBar RobloxPlayer Roblox Riptide 2>/dev/null || true
  run_step "Removing Riptide.app" bash -c "
    rm -rf '$APP_DIR/Riptide.app' 2>/dev/null || sudo rm -rf '$APP_DIR/Riptide.app'
    [ ! -e '$APP_DIR/Riptide.app' ]
  "
  rm -rf "$HOME/Library/Application Support/Riptide" 2>/dev/null || true
  rm -f "$HOME/Library/Preferences/com.riptide.executor.gui.plist" 2>/dev/null || true
  echo
  echo -e "${GUT}${OKC}✓${NC} ${BOLD}Riptide has been removed.${NC}"
  echo -e "${GUT}${WARNC}!${NC} Roblox is untouched and still patched. Restore stock Roblox with:"
  echo "  curl -fsSL $INSTALLER_URL | bash"
}

case "${1:-}" in
  --uninstall|--remove)
    do_uninstall
    exit 0
    ;;
esac

KEY=""
while [ $# -gt 0 ]; do
  case "$1" in
    --key) KEY="${2:-}"; shift 2 ;;
    --key=*) KEY="${1#--key=}"; shift ;;
    *) shift ;;
  esac
done

main() {
  banner

  echo -e "${GUT}${DIM}installing into${NC} ${BOLD}$APP_DIR${NC}"

  TEMP="$(mktemp -d)"
  trap 'rm -rf "$TEMP"' EXIT

  section "Closing Roblox"
  run_step "Killing Roblox processes" bash -c \
    'killall -9 RobloxCrashHandler RobloxMenuBar RobloxPlayer Roblox 2>/dev/null || true'

  section "Checking the release"
  run_step "Verifying Riptide $RIPTIDE_VERSION is downloadable" preflight_payload

  section "Removing previous installs"
  for target in "$APP_DIR/Roblox.app" "$APP_DIR/Riptide.app"; do
    [ -e "$target" ] || continue
    name="$(basename "$target")"
    rm -rf "$target" 2>/dev/null || true
    if [ -e "$target" ]; then
      echo -e "${GUT}${WARNC}!${NC} removing $name needs root…"
      sudo rm -rf "$target" 2>/dev/null || true
    fi
    if [ -e "$target" ]; then
      echo -e "${GUT}${BADC}✕${NC} could not remove $name — delete it by hand, then re-run"
      exit 1
    fi
    echo -e "${GUT}${OKC}✓${NC} removed $name"
  done

  section "Preparing Roblox $RBX_PLAYER"
  run_step "Downloading Roblox (~140 MB)" bash -c "
    curl -# -L '$RBX_URL' -o '$TEMP/Roblox.zip' &&
    verify_md5 '$TEMP/Roblox.zip' '$RBX_MD5' 'Roblox' &&
    unzip -oq '$TEMP/Roblox.zip' -d '$TEMP' &&
    rm -rf '$APP_DIR/Roblox.app' &&
    mv '$TEMP/RobloxPlayer.app' '$APP_DIR/Roblox.app' &&
    xattr -dr com.apple.quarantine '$APP_DIR/Roblox.app' &&
    codesign --remove-signature '$APP_DIR/Roblox.app/Contents/MacOS/RobloxPlayer'
  "

  section "Installing Riptide $RIPTIDE_VERSION"
  run_step "Downloading the Riptide payload" bash -c "
    curl -# -fL '$PAYLOAD_URL' -o '$TEMP/Riptide.zip' &&
    verify_payload '$TEMP/Riptide.zip' '$PAYLOAD_URL' '$PAYLOAD_MD5' &&
    unzip -oq '$TEMP/Riptide.zip' -d '$TEMP' &&
    rm -rf '$APP_DIR/Riptide.app' &&
    mv '$TEMP/Riptide.app' '$APP_DIR/Riptide.app' &&
    xattr -dr com.apple.quarantine '$APP_DIR/Riptide.app'
  "

  # No load command is written into RobloxPlayer. The client's Mach-O header
  # stays stock; Roblox.app's CFBundleExecutable is the launcher, and the
  # launcher execs the real binary with DYLD_INSERT_LIBRARIES set. The dylib's
  # constructor unsets the variable and rewrites its dyld image name (see
  # src/stealth.hpp), so a self-integrity check has nothing to read.
  # The launcher is the bundle's CFBundleExecutable now, so signing it as a
  # bare file fails: codesign resolves it as the app's main executable and
  # validates the whole bundle, which still carries Roblox's signature and a
  # nested RobloxPlayer. Sign the bundle itself, after the new executable and
  # Info.plist are in place. --deep is what reaches the nested player and
  # dylibs; per-file signing in that order is what broke 1.0.41's first upload.
  section "Preparing RobloxPlayer"
  run_step "Installing the launcher" bash -c "
    rm -rf '$APP_DIR/Roblox.app/Contents/MacOS/RobloxPlayerInstaller.app' &&
    rm -rf '$APP_DIR/Roblox.app/Contents/MacOS/RobloxMenuBar.app' &&
    cp '$APP_DIR/Riptide.app/Contents/Resources/riptide-loader' \
       '$APP_DIR/Roblox.app/Contents/MacOS/RiptideLoader' &&
    chmod 755 '$APP_DIR/Roblox.app/Contents/MacOS/RiptideLoader' &&
    plutil -replace CFBundleExecutable -string RiptideLoader \
       '$APP_DIR/Roblox.app/Contents/Info.plist' &&
    codesign --force --deep -s - '$APP_DIR/Roblox.app'
  "


  section "Licence"
  HWID="$(machine_hwid)"
  if [ -z "$KEY" ]; then
    if [ -r /dev/tty ]; then
      printf "%s%s%s " "${GUT}${DIM}" "Paste your licence key (getriptidetoday.web.app/license):" "${NC}"
      read -r KEY < /dev/tty || true
    fi
  fi
  if [ -n "$KEY" ] && is_dev_key "$KEY"; then
    KEY="$DEV_KEY"
    save_licence "$KEY"
    echo -e "${GUT}${OKC}✓${NC} development key accepted — no licence server was contacted"
  elif [ -n "$KEY" ]; then
    KEY="$(normalise_key "$KEY")"
    if [ -z "$KEY" ]; then
      echo -e "${GUT}${BADC}✕${NC} that is not a Riptide key (RPD-XXXX-XXXX-XXXX-XXXX)"
      echo -e "${GUT}${DIM}·${NC} the app will ask again on first launch"
    else
      STATUS="$(licence_status "$KEY" "$HWID")"
      case "$STATUS" in
        active)
          save_licence "$KEY"
          echo -e "${GUT}${OKC}✓${NC} licence accepted — this machine is now bound to it"
          ;;
        suspended)
          save_licence "$KEY"
          echo -e "${GUT}${WARNC}!${NC} licence suspended — Riptide runs without Script Hub, AI or MCP"
          ;;
        banned)
          echo -e "${GUT}${BADC}✕${NC} this licence is banned — Riptide will not install"
          exit 1
          ;;
        device_limit)
          echo -e "${GUT}${BADC}✕${NC} this key is already on 2 machines — reset devices at"
          echo -e "${GUT}${DIM}·${NC} getriptidetoday.web.app/license, then run this again"
          exit 1
          ;;
        offline)
          save_licence "$KEY"
          echo -e "${GUT}${WARNC}!${NC} could not reach the licence server — saved, checked on first launch"
          ;;
        *)
          echo -e "${GUT}${BADC}✕${NC} that key was not recognised — the app will ask again"
          ;;
      esac
    fi
  else
    echo -e "${GUT}${WARN}!${NC} no key given — Riptide will ask on first launch${NC}"
  fi

  section "Community"
  echo -e "${GUT}${DIM}·${NC} licence handled — opening the Riptide Discord server"
  echo -e "${GUT}${DIM}·${NC} https://discord.gg/NK7vMNNWah"
  open "https://discord.gg/NK7vMNNWah" 2>/dev/null || true

  section "Setting up the workspace"
  mkdir -p "$HOME/Documents/Riptide/workspace" "$HOME/Documents/Riptide/autoexec"
  echo -e "${GUT}${OKC}✓${NC} ~/Documents/Riptide/workspace + autoexec ready"

  section "Riptide AI (MCP assistant)"
  if command -v node >/dev/null 2>&1; then
    NODE_BIN="$(command -v node)"
    echo -e "${GUT}${OKC}✓${NC} Node runtime found ($NODE_BIN)"
    if [ -d "$APP_DIR/Riptide.app/Contents/Resources/ai" ]; then
      echo -e "${GUT}${OKC}✓${NC} AI bundle shipped inside the app — MCP server ready"
      echo -e "${GUT}${DIM}·${NC} The first macOS executor with an AI MCP. Connect it from the app:"
      echo -e "${GUT}${DIM}·${NC}   Settings → AI & MCP (Claude Desktop, Cursor, or any MCP client)."
    else
      echo -e "${WARN} Riptide.app has no Contents/Resources/ai — rebuild the payload so the"
      echo -e "${WARN} AI side is included (tools/build-ui.sh copies it when it is built)."
    fi
  else
    echo -e "${WARN} Node.js not found — the AI assistant and MCP server need it."
    echo -e "${WARN} Install it with:  brew install node"
  fi

  surf_report
  echo -e "${GUT}${DIM}update${NC}    ${DIM}curl -fsSL $INSTALLER_URL | bash${NC}"
  echo -e "${GUT}${DIM}uninstall${NC} ${DIM}bash install.sh --uninstall${NC}"

  open "$APP_DIR/Roblox.app"
  open "$APP_DIR/Riptide.app"
}

main "$@"