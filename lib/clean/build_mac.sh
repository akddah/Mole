#!/bin/bash
# Build Mac caches (flutter-ship's testflight / playstore and the store-builds runner):
#   - build copies of apps not built for a while, in ~/Library/Caches/{playstore,testflight}/<app>
#   - Gradle versions no build has used for a while (~/.gradle/caches/<version> and its wrapper)
# Both come back by themselves on the next build of that app (slower that one time).
# Runs only on a Mac with flutter-ship installed, never while a build runs, and stops
# the moment one starts.
#
#   MOLE_BUILD_COPY_DAYS=3        keep build copies used in the last 3 days
#   MOLE_GRADLE_UNUSED_DAYS=14    keep Gradle versions used in the last 14 days

set -euo pipefail

MOLE_BUILD_COPY_DAYS=${MOLE_BUILD_COPY_DAYS:-3}
MOLE_GRADLE_UNUSED_DAYS=${MOLE_GRADLE_UNUSED_DAYS:-14}

# 0 when a store build is running: a testflight / playstore script or a runner job.
_build_mac_busy() {
    pgrep -f '/\.local/bin/(testflight|playstore)(-[A-Za-z0-9_-]+)?( |$)' > /dev/null 2>&1 && return 0
    pgrep -f 'Runner\.Worker' > /dev/null 2>&1 && return 0
    return 1
}

# safe_clean_guarded callback: a build that starts mid-clean stops the batch.
_build_mac_delete_guard() {
    [[ "${DRY_RUN:-false}" == "true" ]] && return 0
    _build_mac_busy && return 1
    return 0
}

# Days since $1 last changed (whole days), or a large number when unknown.
_build_mac_age_days() {
    local m
    m=$(stat -f %m "$1" 2> /dev/null) || {
        echo 99999
        return
    }
    echo $((($(date +%s) - m) / 86400))
}

# A build copy was last used when its newest logs/<time> folder was made
# (each run makes one); the folder's own time when it has no logs.
_build_mac_copy_age() {
    local dir="$1"
    if [[ -d "$dir/logs" && ! -L "$dir/logs" ]]; then
        _build_mac_age_days "$dir/logs"
    else
        _build_mac_age_days "$dir"
    fi
}

# A Gradle version was last used when one of its lock files last changed
# (every build touches caches/<version>/*/*.lock).
_build_mac_gradle_age() {
    local dir="$1" newest=0 m f
    for f in "$dir"/*/*.lock; do
        [[ -e "$f" ]] || continue
        m=$(stat -f %m "$f" 2> /dev/null) || continue
        [[ $m -gt $newest ]] && newest=$m
    done
    [[ $newest -gt 0 ]] || {
        _build_mac_age_days "$dir"
        return
    }
    echo $((($(date +%s) - newest) / 86400))
}

clean_build_mac() {
    [[ -x "$HOME/.local/bin/playstore" || -x "$HOME/.local/bin/testflight" ]] || return 0

    if _build_mac_busy; then
        stop_section_spinner
        echo -e "  ${GRAY}${ICON_WARNING}${NC} Flutter build caches · skipped (a build is running)"
        note_activity
        return 0
    fi

    # Build copies of apps not built in MOLE_BUILD_COPY_DAYS days.
    local -a copies=()
    local tool dir age
    for tool in playstore testflight; do
        local root="$HOME/Library/Caches/$tool"
        [[ -d "$root" && ! -L "$root" ]] || continue
        for dir in "$root"/*/; do
            dir="${dir%/}"
            [[ -d "$dir" && ! -L "$dir" ]] || continue
            age=$(_build_mac_copy_age "$dir")
            [[ $age -ge $MOLE_BUILD_COPY_DAYS ]] && copies+=("$dir")
        done
    done
    if [[ ${#copies[@]} -gt 0 ]]; then
        safe_clean_guarded _build_mac_delete_guard "${copies[@]}" \
            "Flutter build copies · ${#copies[@]} apps not built in ${MOLE_BUILD_COPY_DAYS}+ days" || return $?
    fi

    # Gradle versions no build used in MOLE_GRADLE_UNUSED_DAYS days, with their wrapper.
    local gradle="$HOME/.gradle"
    [[ -d "$gradle/caches" && ! -L "$gradle" ]] || return 0
    local -a old=()
    local version w
    for dir in "$gradle/caches"/[0-9]*.*/; do
        dir="${dir%/}"
        [[ -d "$dir" && ! -L "$dir" ]] || continue
        version="${dir##*/}"
        [[ "$version" =~ ^[0-9]+(\.[0-9]+)+$ ]] || continue
        age=$(_build_mac_gradle_age "$dir")
        [[ $age -ge $MOLE_GRADLE_UNUSED_DAYS ]] || continue
        old+=("$dir")
        for w in "$gradle/wrapper/dists/gradle-$version-all" "$gradle/wrapper/dists/gradle-$version-bin"; do
            [[ -d "$w" && ! -L "$w" ]] && old+=("$w")
        done
    done
    if [[ ${#old[@]} -gt 0 ]]; then
        safe_clean_guarded _build_mac_delete_guard "${old[@]}" \
            "Gradle versions unused for ${MOLE_GRADLE_UNUSED_DAYS}+ days" || return $?
    fi
    return 0
}
