#!/usr/bin/env bash
set -euo pipefail

# Safe cleanup for verify-clipjet runs:
# - Kills ONLY a PID explicitly recorded in state.env as SPAWNED_PID (never kills pre-existing user ClipJetApp)
# - Deletes ONLY temp storage directories recorded in TEMP_STORAGE_DIRS
# - Permanently preserves EVIDENCE_DIR and verifies evidence artifacts remain intact.

EVIDENCE_DIR=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --evidence-dir)
            EVIDENCE_DIR="${2:-}"
            shift 2
            ;;
        -h|--help)
            echo "Usage: $0 --evidence-dir <dir>"
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

if [[ -z "${EVIDENCE_DIR}" ]]; then
    echo "Error: --evidence-dir is required" >&2
    exit 2
fi

if [[ ! -d "${EVIDENCE_DIR}" ]]; then
    echo "Error: evidence directory does not exist: ${EVIDENCE_DIR}" >&2
    exit 1
fi

STATE_FILE="${EVIDENCE_DIR}/state.env"
SPAWNED_PID=""
TEMP_STORAGE_DIRS=()

if [[ -f "${STATE_FILE}" ]]; then
    # shellcheck disable=SC1090
    source "${STATE_FILE}"
fi

if [[ -n "${SPAWNED_PID}" ]]; then
    if kill -0 "${SPAWNED_PID}" 2>/dev/null; then
        CMD="$(ps -p "${SPAWNED_PID}" -o command= 2>/dev/null || true)"
        if [[ "${CMD}" == *"ClipJetApp"* ]]; then
            echo "Stopping verification-spawned ClipJetApp PID ${SPAWNED_PID}..."
            kill -TERM "${SPAWNED_PID}" 2>/dev/null || true
            for _ in 1 2 3 4 5 6 7 8 9 10; do
                kill -0 "${SPAWNED_PID}" 2>/dev/null || break
                sleep 0.2
            done
            if kill -0 "${SPAWNED_PID}" 2>/dev/null; then
                kill -KILL "${SPAWNED_PID}" 2>/dev/null || true
            fi
        else
            echo "Refusing to kill PID ${SPAWNED_PID}: command is no longer ClipJetApp (${CMD:-unknown})"
        fi
    else
        echo "Recorded SPAWNED_PID ${SPAWNED_PID} already exited."
    fi
fi

if [[ ${#TEMP_STORAGE_DIRS[@]} -gt 0 ]]; then
    for dir in "${TEMP_STORAGE_DIRS[@]}"; do
        if [[ -n "${dir}" && "${dir}" == /tmp/clipjet-verify-* && -d "${dir}" ]]; then
            rm -rf "${dir}"
            echo "Removed temporary storage: ${dir}"
        fi
    done
fi

# Verify evidence artifacts survived cleanup intact.
ARTIFACT_COUNT="$(find "${EVIDENCE_DIR}" -maxdepth 2 -type f ! -name 'state.env' -size +0c | wc -l | tr -d ' ')"
if [[ "${ARTIFACT_COUNT}" -eq 0 ]]; then
    echo "FAIL: no non-empty evidence artifacts remain in ${EVIDENCE_DIR}" >&2
    exit 1
fi

echo "Cleanup complete. Preserved ${ARTIFACT_COUNT} evidence file(s) in ${EVIDENCE_DIR}:"
find "${EVIDENCE_DIR}" -maxdepth 2 -type f -exec ls -lh {} +
