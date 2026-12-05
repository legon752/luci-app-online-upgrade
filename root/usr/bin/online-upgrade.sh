#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
#
# Online firmware upgrade from GitHub Releases (hardened).
#
# Usage:
#   online-upgrade.sh check          Look for newer firmware for this router
#   online-upgrade.sh start [force]  Start the upgrade in the background
#   online-upgrade.sh status         Print the current upgrade state
#   online-upgrade.sh log            Print the log of the last upgrade
#   online-upgrade.sh upgrade [force] Run the upgrade in the foreground
#
# Safety rules:
#   - Release metadata always comes straight from api.github.com over HTTPS.
#   - Only this router's sysupgrade image is accepted, and only one match.
#   - The download must match the SHA-256 digest GitHub reports for it.
#   - The image must pass "sysupgrade -T" before anything is flashed.
#   - Older or identical builds are refused unless "force" is given.

STATE_DIR=/tmp/online-upgrade
LOG="$STATE_DIR/log"
STATUS="$STATE_DIR/status"
LOCK="$STATE_DIR/lock"
JSON="$STATE_DIR/release.json"
FW="$STATE_DIR/firmware.bin"
API="https://api.github.com"
DATE_RE='[0-9]{2}\.[0-9]{2}\.[0-9]{2}-[0-9]{2}\.[0-9]{2}\.[0-9]{2}'
SYSTEM_JS=/www/luci-static/resources/view/status/include/10_system.js

mkdir -p "$STATE_DIR"
chmod 700 "$STATE_DIR"

get_uci() { uci -q get "online-upgrade.settings.$1"; }

REPO="$(get_uci repo)"
TAG="$(get_uci tag)"
PATTERN="$(get_uci firmware_pattern)"
PROXY="$(get_uci proxy)"
KEEP="$(get_uci keep_config)"
[ -n "$REPO" ] || REPO="legon752/OpenWRT-CI"
[ "$KEEP" = "0" ] || KEEP=1

say() { echo "$*"; }
die() {
	say "ERROR: $*"
	echo "failed:$*" > "$STATUS"
	exit 1
}

validate_settings() {
	echo "$REPO" | grep -qE '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' ||
		die "invalid repository name: $REPO"
	[ -z "$TAG" ] || echo "$TAG" | grep -qE '^[A-Za-z0-9_.+-]+$' ||
		die "invalid release tag: $TAG"
	[ -z "$PROXY" ] || echo "$PROXY" | grep -qE '^https://[A-Za-z0-9.-]+(:[0-9]+)?/([A-Za-z0-9._~/-]*)$' ||
		die "the download proxy must be an https:// URL ending with /"
}

# "jdcloud,re-cs-02" -> "jdcloud_re-cs-02", which is how the image files are named
board_id() {
	sed -n '1s/,/_/p' /tmp/sysinfo/board_name 2>/dev/null
}

firmware_pattern() {
	if [ -n "$PATTERN" ]; then
		echo "$PATTERN"
		return
	fi
	local board
	board="$(board_id)"
	[ -n "$board" ] || die "cannot read /tmp/sysinfo/board_name"
	board="$(echo "$board" | sed 's/[.[\*^$+?(){}|]/\\&/g')"
	echo "-${board}-squashfs-sysupgrade-.*\\.(bin|itb|img)\$"
}

# Build date of the running firmware, e.g. 26.12.04-10.36.30
current_build() {
	local d
	d="$(grep -oE "$DATE_RE" "$SYSTEM_JS" 2>/dev/null | head -n1)"
	[ -n "$d" ] || d="$(uci -q get online-upgrade.settings.installed_build)"
	echo "$d"
}

api_get() {
	local code
	code="$(curl -sS -L --proto '=https' --tlsv1.2 --connect-timeout 15 --max-time 60 \
		-H 'Accept: application/vnd.github+json' \
		-H 'User-Agent: luci-app-online-upgrade' \
		-o "$JSON" -w '%{http_code}' "$API$1")"
	case "$code" in
		200) return 0 ;;
		403|429) die "GitHub API rate limit reached (60 requests per hour); try again later" ;;
		404) die "not found on GitHub: $1" ;;
		*) die "GitHub API request failed (HTTP ${code:-none})" ;;
	esac
}

# Sets REL_TAG, ASSET_NAME, ASSET_URL, ASSET_SIZE, ASSET_DIGEST
find_firmware() {
	local pat prefix i names match count
	pat="$(firmware_pattern)"
	REL_TAG=""

	if [ -n "$TAG" ]; then
		api_get "/repos/$REPO/releases/tags/$TAG"
		set -- "@"
	else
		api_get "/repos/$REPO/releases?per_page=30"
		set --
		i=0
		while [ "$i" -lt 30 ]; do
			set -- "$@" "@[$i]"
			i=$((i + 1))
		done
	fi

	for prefix in "$@"; do
		[ -n "$(jsonfilter -i "$JSON" -e "$prefix.tag_name" 2>/dev/null)" ] || break
		[ "$(jsonfilter -i "$JSON" -e "$prefix.draft")" = "true" ] && continue
		[ "$(jsonfilter -i "$JSON" -e "$prefix.prerelease")" = "true" ] && continue

		names="$(jsonfilter -i "$JSON" -e "$prefix.assets[*].name" 2>/dev/null)"
		match="$(echo "$names" | grep -E -e "$pat")"
		[ -n "$match" ] || continue

		count="$(echo "$match" | wc -l)"
		[ "$count" -eq 1 ] || die "$count files match '$pat' in one release; set a stricter firmware pattern"
		echo "$match" | grep -qE '^[A-Za-z0-9._+-]+$' || die "unexpected file name: $match"

		REL_TAG="$(jsonfilter -i "$JSON" -e "$prefix.tag_name")"
		ASSET_NAME="$match"
		ASSET_URL="$(jsonfilter -i "$JSON" -e "$prefix.assets[@.name='$match'].browser_download_url")"
		ASSET_SIZE="$(jsonfilter -i "$JSON" -e "$prefix.assets[@.name='$match'].size")"
		ASSET_DIGEST="$(jsonfilter -i "$JSON" -e "$prefix.assets[@.name='$match'].digest")"
		break
	done
	rm -f "$JSON"

	[ -n "$REL_TAG" ] || die "no firmware matching '$pat' was found in $REPO"
	case "$ASSET_URL" in
		"https://github.com/$REPO/releases/download/"*) ;;
		*) die "unexpected download address: $ASSET_URL" ;;
	esac
	echo "$ASSET_SIZE" | grep -qE '^[0-9]+$' || die "GitHub did not report the file size"
	case "$ASSET_DIGEST" in
		sha256:*) ASSET_DIGEST="${ASSET_DIGEST#sha256:}" ;;
		*) die "GitHub did not report a SHA-256 digest for $ASSET_NAME; refusing to continue" ;;
	esac
	echo "$ASSET_DIGEST" | grep -qE '^[0-9a-f]{64}$' || die "malformed SHA-256 digest"
}

# Prints "newer", "same", "older" or "unknown"
compare_builds() {
	local cur="$1" new="$2"
	[ -n "$new" ] && [ -n "$cur" ] || { echo unknown; return; }
	[ "$cur" = "$new" ] && { echo same; return; }
	[ "$(printf '%s\n%s\n' "$cur" "$new" | sort | tail -n1)" = "$new" ] && echo newer || echo older
}

# Sets the ASSET_* variables plus CUR_BUILD, NEW_BUILD and RESULT.
# Must run in the current shell (not in $(...)) so the variables survive.
do_check() {
	validate_settings
	find_firmware
	CUR_BUILD="$(current_build)"
	NEW_BUILD="$(echo "$ASSET_NAME" | grep -oE "$DATE_RE" | head -n1)"
	RESULT="$(compare_builds "$CUR_BUILD" "$NEW_BUILD")"
}

print_check() {
	echo "board=$(board_id)"
	echo "repo=$REPO"
	echo "release=$REL_TAG"
	echo "file=$ASSET_NAME"
	echo "size=$ASSET_SIZE"
	echo "sha256=$ASSET_DIGEST"
	echo "current=$CUR_BUILD"
	echo "latest=$NEW_BUILD"
	echo "result=$RESULT"
}

lock() {
	if ! mkdir "$LOCK" 2>/dev/null; then
		local pid
		pid="$(cat "$LOCK/pid" 2>/dev/null)"
		if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
			die "an upgrade is already running"
		fi
		rm -rf "$LOCK"
		mkdir "$LOCK" || die "cannot create lock"
	fi
	echo $$ > "$LOCK/pid"
}

do_upgrade() {
	local force="$1" avail need got url opts

	lock
	trap 'rm -rf "$LOCK"' EXIT
	echo "checking" > "$STATUS"

	do_check
	print_check | sed 's/^/  /'

	case "$RESULT" in
		newer) ;;
		*)
			[ "$force" = "force" ] ||
				die "the latest build is not newer than this one ($RESULT); use Force reinstall to flash it anyway"
			say "Forced: flashing even though the build is $RESULT."
			;;
	esac

	avail="$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo)"
	need=$((ASSET_SIZE / 1024 + 65536))
	[ "${avail:-0}" -gt "$need" ] ||
		die "not enough free memory: need $((need / 1024)) MB, have $((${avail:-0} / 1024)) MB"

	url="$ASSET_URL"
	[ -z "$PROXY" ] || url="$PROXY$ASSET_URL"

	echo "downloading" > "$STATUS"
	say ""
	say "Downloading $ASSET_NAME ($((ASSET_SIZE / 1048576)) MB)"
	[ -z "$PROXY" ] || say "  via proxy $PROXY (the SHA-256 check still applies)"
	rm -f "$FW"
	curl -sS -L --fail --proto '=https' --tlsv1.2 --connect-timeout 20 --max-time 1800 \
		-H 'User-Agent: luci-app-online-upgrade' -o "$FW" "$url" ||
		{ rm -f "$FW"; die "download failed"; }

	echo "verifying" > "$STATUS"
	got="$(wc -c < "$FW" | tr -d ' ')"
	[ "$got" = "$ASSET_SIZE" ] || { rm -f "$FW"; die "size mismatch: expected $ASSET_SIZE bytes, got $got"; }

	got="$(sha256sum "$FW" | cut -d' ' -f1)"
	[ "$got" = "$ASSET_DIGEST" ] || { rm -f "$FW"; die "SHA-256 mismatch: the download is corrupted or was altered"; }
	say "SHA-256 OK: $got"

	sysupgrade -T "$FW" || { rm -f "$FW"; die "sysupgrade rejected the image for this router"; }
	say "Image check OK"

	uci set online-upgrade.settings.installed_build="$NEW_BUILD"
	uci commit online-upgrade
	sync

	opts=""
	[ "$KEEP" = "1" ] || opts="-n"

	echo "flashing" > "$STATUS"
	say ""
	say "Flashing now. Do not power off the router; it will reboot by itself."
	trap - EXIT
	rm -rf "$LOCK"
	# procd hands over to the upgrade process by exec'ing it, so the ubus call
	# inside sysupgrade returns at once, long before stage 2 reads the image.
	# The image must therefore stay in place: never delete it here. Stage 2
	# kills this script when it starts; if we are still alive after a few
	# minutes, the upgrade really did not start.
	# shellcheck disable=SC2086
	sysupgrade $opts "$FW" < /dev/null
	say "sysupgrade handed over (exit code $?); waiting for the reboot…"
	sleep 300
	die "the router did not reboot; the image is still at $FW (try System → Backup / Flash Firmware)"
}

case "$1" in
	check)
		echo "checking" > "$STATUS"
		do_check
		print_check
		echo "idle" > "$STATUS"
		;;
	upgrade)
		[ -z "$2" ] || [ "$2" = "force" ] || die "unknown option: $2"
		do_upgrade "$2"
		;;
	start)
		[ -z "$2" ] || [ "$2" = "force" ] || die "unknown option: $2"
		echo "starting" > "$STATUS"
		: > "$LOG"
		chmod 600 "$LOG"
		setsid /bin/sh "$0" upgrade $2 < /dev/null >> "$LOG" 2>&1 &
		echo "started"
		;;
	status)
		cat "$STATUS" 2>/dev/null || echo idle
		;;
	log)
		cat "$LOG" 2>/dev/null
		;;
	*)
		echo "usage: $0 check | start [force] | status | log | upgrade [force]" >&2
		exit 2
		;;
esac
