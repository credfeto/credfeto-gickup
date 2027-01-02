#!/usr/bin/env bats

# Tests ./update in a throwaway checkout of a local origin, with fake sudo and
# systemctl, stub backup/install and firewall/configure scripts, and its lock,
# link and unit paths moved under a temporary root (GICKUP_UPDATE_ROOT).

bats_require_minimum_version 1.5.0

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"

    export GIT_CONFIG_GLOBAL=/dev/null
    export GIT_CONFIG_NOSYSTEM=1
    export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.invalid
    export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.invalid
    unset GICKUP_UPDATE_LOCKED GICKUP_UPDATE_TRIGGER GICKUP_UPDATE_PULLED GICKUP_UPDATE_CHANGED UPDATE_ALREADY_PULLED

    export GICKUP_UPDATE_ROOT="${BATS_TEST_TMPDIR}/root"
    export FAKE_LOG="${BATS_TEST_TMPDIR}/log"
    FAKE_BIN="${BATS_TEST_TMPDIR}/bin"
    ORIGIN="${BATS_TEST_TMPDIR}/origin.git"
    UPSTREAM="${BATS_TEST_TMPDIR}/upstream"
    CHECKOUT="${BATS_TEST_TMPDIR}/checkout"
    LOCK_FILE="${GICKUP_UPDATE_ROOT}/run/gickup-update.lock"
    TIMER="${GICKUP_UPDATE_ROOT}/etc/systemd/system/gickup-update.timer"

    mkdir -p "${GICKUP_UPDATE_ROOT}/run" "${GICKUP_UPDATE_ROOT}/usr/local/sbin" \
        "${GICKUP_UPDATE_ROOT}/etc/systemd/system" "${FAKE_LOG}" "${FAKE_BIN}"
    : > "${FAKE_LOG}/installs"
    : > "${FAKE_LOG}/systemctl"

    write_fake sudo <<'FAKE'
exec "$@"
FAKE
    # gickup-backup.service is active only when FAKE_BACKUP_ACTIVE=1.
    write_fake systemctl <<'FAKE'
printf '%s\n' "$*" >> "${FAKE_LOG}/systemctl"
if [ "$*" = "is-active --quiet gickup-backup.service" ]; then
    [ "${FAKE_BACKUP_ACTIVE:-}" = "1" ]
    exit
fi
exit 0
FAKE
    export PATH="${FAKE_BIN}:${PATH}"

    git init --quiet --initial-branch=main "${UPSTREAM}"
    cp "${REPO_ROOT}/update" "${UPSTREAM}/update"
    mkdir -p "${UPSTREAM}/systemd" "${UPSTREAM}/backup" "${UPSTREAM}/firewall"
    cp "${REPO_ROOT}/systemd/gickup-update.service" "${REPO_ROOT}/systemd/gickup-update.timer" "${UPSTREAM}/systemd/"
    write_stub "${UPSTREAM}/backup/install" backup
    write_stub "${UPSTREAM}/firewall/configure" firewall
    git -C "${UPSTREAM}" add .
    git -C "${UPSTREAM}" commit --quiet -m "first"
    git clone --quiet --bare "${UPSTREAM}" "${ORIGIN}"
    git -C "${UPSTREAM}" remote add origin "${ORIGIN}"
    git clone --quiet "${ORIGIN}" "${CHECKOUT}"
}

# $1 name; the body is read from stdin.
write_fake() {
    {
        printf '#!/bin/sh\n'
        cat
    } > "${FAKE_BIN}/$1"
    chmod +x "${FAKE_BIN}/$1"
}

# $1 path, $2 label. Records that it ran, and the safe.directory it was given.
write_stub() {
    {
        printf '#!/bin/sh\nLABEL=%s\n' "$2"
        cat <<'STUB'
printf '%s %s=%s\n' "${LABEL}" "${GIT_CONFIG_KEY_0:-}" "${GIT_CONFIG_VALUE_0:-}" >> "${FAKE_LOG}/installs"
STUB
    } > "$1"
    chmod +x "$1"
}

new_upstream_commit() {
    git -C "${UPSTREAM}" commit --quiet --allow-empty -m "$1"
    git -C "${UPSTREAM}" push --quiet origin main
}

set_env() {
    printf '%s\n' "$@" > "${CHECKOUT}/.env"
}

@test "the timer fires at minute 50 when UPDATE_MINUTE is not set" {
    run "${CHECKOUT}/update"
    [ "${status}" -eq 0 ]
    grep -qxF 'OnCalendar=*-*-* *:50:00' "${TIMER}"
    [[ "${output}" == *"hourly at minute 50"* ]]
}

@test "UPDATE_MINUTE from .env sets the minute, zero-padded" {
    set_env "UPDATE_MINUTE=7"
    run "${CHECKOUT}/update"
    [ "${status}" -eq 0 ]
    grep -qxF 'OnCalendar=*-*-* *:07:00' "${TIMER}"
}

@test "a quoted UPDATE_MINUTE is accepted and the last assignment wins" {
    set_env "UPDATE_MINUTE=12" 'UPDATE_MINUTE="15"'
    run "${CHECKOUT}/update"
    [ "${status}" -eq 0 ]
    grep -qxF 'OnCalendar=*-*-* *:15:00' "${TIMER}"
}

@test "an UPDATE_MINUTE that is not a single minute 0-59 fails before anything changes" {
    new_upstream_commit "second"
    for VALUE in 60 '*/5' '5,35' abc -1; do
        set_env "UPDATE_MINUTE=${VALUE}"
        run "${CHECKOUT}/update"
        [ "${status}" -eq 1 ]
        [[ "${output}" == *"is '${VALUE}', not a single minute 0-59"* ]]
    done
    [ ! -e "${TIMER}" ]
    [ ! -s "${FAKE_LOG}/installs" ]
    [ "$(git -C "${CHECKOUT}" rev-parse HEAD)" != "$(git -C "${ORIGIN}" rev-parse main)" ]
}

@test "the update is skipped, exit 0, while gickup-backup.service is active" {
    new_upstream_commit "second"
    FAKE_BACKUP_ACTIVE=1 run "${CHECKOUT}/update"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"gickup-backup.service is running; skipping the update"* ]]
    [ ! -s "${FAKE_LOG}/installs" ]
    [ ! -e "${TIMER}" ]
    [ "$(git -C "${CHECKOUT}" rev-parse HEAD)" != "$(git -C "${ORIGIN}" rev-parse main)" ]
}

@test "a manual run fails while another update holds the lock" {
    touch "${LOCK_FILE}"
    exec 9< "${LOCK_FILE}"
    flock -n 9
    run "${CHECKOUT}/update"
    exec 9<&-
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Another update is already running"* ]]
    [ ! -s "${FAKE_LOG}/installs" ]
}

@test "the service waits for the lock, then skips with exit 75, a success status, if it stays held" {
    SERVICE="${REPO_ROOT}/systemd/gickup-update.service"
    grep -qxF 'SuccessExitStatus=75' "${SERVICE}"
    COMMAND="$(sed -n 's/^ExecStart=//p' "${SERVICE}")"
    [[ "${COMMAND}" == "/usr/bin/flock -w 120 -E 75 /run/gickup-update.lock /usr/local/sbin/gickup-update" ]]

    # The same command with a 1 second wait, so the test does not take 2 minutes.
    touch "${LOCK_FILE}"
    exec 9< "${LOCK_FILE}"
    flock -n 9
    GICKUP_UPDATE_LOCKED=1 GICKUP_UPDATE_TRIGGER=timer run flock -w 1 -E 75 "${LOCK_FILE}" "${CHECKOUT}/update"
    exec 9<&-
    [ "${status}" -eq 75 ]
    [ ! -s "${FAKE_LOG}/installs" ]
}

@test "the service runs once a lock held briefly by another job is released" {
    new_upstream_commit "second"
    touch "${LOCK_FILE}"
    READY="${BATS_TEST_TMPDIR}/holder-ready"
    flock "${LOCK_FILE}" sh -c 'touch "$1"; sleep 2' sh "${READY}" 3>&- &
    HOLDER=$!
    timeout 10 sh -c 'until [ -e "$1" ]; do sleep 0.1; done' sh "${READY}"

    GICKUP_UPDATE_LOCKED=1 GICKUP_UPDATE_TRIGGER=timer run flock -w 120 -E 75 "${LOCK_FILE}" "${CHECKOUT}/update"
    wait "${HOLDER}"
    [ "${status}" -eq 0 ]
    [ "$(git -C "${CHECKOUT}" rev-parse HEAD)" = "$(git -C "${ORIGIN}" rev-parse main)" ]
    [ -s "${FAKE_LOG}/installs" ]
}

@test "firewall/sync takes the same lock as ./update and the service, without waiting" {
    UPDATE_LOCK="$(sed -n 's|^LOCK_FILE="\$.GICKUP_UPDATE_ROOT:-.\(.*\)"$|\1|p' "${REPO_ROOT}/update")"
    SYNC_LOCK="$(sed -n 's|^UPDATE_LOCK_FILE="\(.*\)"$|\1|p' "${REPO_ROOT}/firewall/sync")"
    SERVICE_LOCK="$(sed -n 's|^ExecStart=/usr/bin/flock .* \(/[^ ]*\) /usr/local/sbin/gickup-update$|\1|p' \
        "${REPO_ROOT}/systemd/gickup-update.service")"
    [ "${UPDATE_LOCK}" = "/run/gickup-update.lock" ]
    [ "${SYNC_LOCK}" = "${UPDATE_LOCK}" ]
    [ "${SERVICE_LOCK}" = "${UPDATE_LOCK}" ]
    grep -qxE 'exec 8> "\$\{UPDATE_LOCK_FILE\}"' "${REPO_ROOT}/firewall/sync"
    grep -qxF 'if ! flock -n 8; then' "${REPO_ROOT}/firewall/sync"
}

@test "every script that pulls the checkout pulls fast-forward only" {
    PULLS="$(grep -hE '^[^#]*(git|repo_git)( -C "[^"]*")? pull( |$)' "${REPO_ROOT}/update" "${REPO_ROOT}/firewall/sync")"
    [ "$(printf '%s\n' "${PULLS}" | wc -l)" -eq 2 ]
    run grep -vF -- ' pull --ff-only' <<< "${PULLS}"
    [ "${status}" -eq 1 ]
}

@test "a manual run with no new commits still installs, with the checkout as a safe.directory" {
    run "${CHECKOUT}/update"
    [ "${status}" -eq 0 ]
    [ "$(cat "${FAKE_LOG}/installs")" = "backup safe.directory=${CHECKOUT}
firewall safe.directory=${CHECKOUT}" ]
    [ "$(readlink "${GICKUP_UPDATE_ROOT}/usr/local/sbin/gickup-update")" = "${CHECKOUT}/update" ]
    grep -qxF 'enable gickup-update.timer' "${FAKE_LOG}/systemctl"
}

@test "a scheduled run with no new commits does not install" {
    GICKUP_UPDATE_TRIGGER=timer run "${CHECKOUT}/update"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"No new commits; nothing to install"* ]]
    [ ! -s "${FAKE_LOG}/installs" ]
}

@test "a scheduled run that pulls new commits installs them" {
    new_upstream_commit "second"
    GICKUP_UPDATE_TRIGGER=timer run "${CHECKOUT}/update"
    [ "${status}" -eq 0 ]
    [ "$(git -C "${CHECKOUT}" rev-parse HEAD)" = "$(git -C "${ORIGIN}" rev-parse main)" ]
    [ "$(wc -l < "${FAKE_LOG}/installs")" -eq 2 ]
}

@test "unchanged units are not reinstalled and systemd is not reloaded" {
    run "${CHECKOUT}/update"
    [ "${status}" -eq 0 ]
    : > "${FAKE_LOG}/systemctl"
    run "${CHECKOUT}/update"
    [ "${status}" -eq 0 ]
    run ! grep -qxF 'daemon-reload' "${FAKE_LOG}/systemctl"
}

@test "a failing install step fails the update" {
    printf '#!/bin/sh\nexit 3\n' > "${CHECKOUT}/firewall/configure"
    run "${CHECKOUT}/update"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Failed to configure the host firewall"* ]]
}
