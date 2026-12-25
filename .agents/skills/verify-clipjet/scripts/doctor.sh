#!/usr/bin/env bash
set -euo pipefail

# Read-only health check for ClipJet verification (Tier 1 isolated & Tier 2 live GUI).
# Never mutates SQLite, settings.json, pasteboard, or running processes.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../../../.." && pwd)"
EVIDENCE_DIR=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --evidence-dir)
            EVIDENCE_DIR="${2:-}"
            shift 2
            ;;
        -h|--help)
            echo "Usage: $0 [--evidence-dir <dir>]"
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

run_doctor() {
    local app_bundle="${REPO_ROOT}/dist/ClipJet.app"
    local app_bin="${app_bundle}/Contents/MacOS/ClipJetApp"
    local cli_bin="${REPO_ROOT}/dist/clipjet-cli"
    local debug_cli="${REPO_ROOT}/.build/debug/clipjet-cli"
    local lock_file="/tmp/clipjet-$(id -u).lock"
    local live_db="${HOME}/Library/Application Support/ClipJet/clipjet.sqlite"

    local tier1_status="READY"
    local tier1_reasons=()
    local tier2_status="READY"
    local tier2_reasons=()

    echo "=== ClipJet Verification Doctor ==="
    echo "Timestamp: $(date '+%Y-%m-%d %H:%M:%S %z')"
    echo "Repo:      ${REPO_ROOT}"
    echo "Branch:    $(git -C "${REPO_ROOT}" rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown) @ $(git -C "${REPO_ROOT}" rev-parse --short HEAD 2>/dev/null || echo unknown)"
    local dirty_count
    dirty_count="$(git -C "${REPO_ROOT}" status --short 2>/dev/null | wc -l | tr -d ' ')"
    echo "Dirty:     ${dirty_count} path(s)"
    echo ""

    echo "--- Tooling ---"
    for tool in swift sqlite3 codesign plutil jq cua-driver; do
        local path
        path="$(command -v "${tool}" 2>/dev/null || true)"
        if [[ -n "${path}" ]]; then
            printf "  %-12s OK (%s)\n" "${tool}" "${path}"
        else
            printf "  %-12s MISSING\n" "${tool}"
            if [[ "${tool}" == "swift" || "${tool}" == "sqlite3" || "${tool}" == "jq" ]]; then
                tier1_status="BLOCKED"
                tier1_reasons+=("missing ${tool}")
            fi
            if [[ "${tool}" == "cua-driver" ]]; then
                tier2_status="BLOCKED"
                tier2_reasons+=("missing cua-driver")
            fi
        fi
    done
    echo ""

    echo "--- Build Artifacts & Freshness ---"
    local newest_src_epoch=0
    local newest_src_file=""
    local newest_cli_src_epoch=0
    local newest_cli_src_file=""
    while IFS= read -r src_file; do
        local mtime rel_path
        mtime="$(stat -f '%m' "${src_file}")"
        rel_path="${src_file#${REPO_ROOT}/}"
        if (( mtime > newest_src_epoch )); then
            newest_src_epoch="${mtime}"
            newest_src_file="${rel_path}"
        fi
        if [[ "${rel_path}" == Sources/ClipJetCore/* || "${rel_path}" == Sources/ClipJetCLI/* ]]; then
            if (( mtime > newest_cli_src_epoch )); then
                newest_cli_src_epoch="${mtime}"
                newest_cli_src_file="${rel_path}"
            fi
        fi
    done < <(find "${REPO_ROOT}/Sources" -name '*.swift' -type f)
    echo "  Newest app source: ${newest_src_file:-none} (epoch ${newest_src_epoch})"
    echo "  Newest CLI source: ${newest_cli_src_file:-none} (epoch ${newest_cli_src_epoch})"

    local app_mtime=0
    if [[ -x "${app_bin}" ]]; then
        app_mtime="$(stat -f '%m' "${app_bin}")"
        echo "  dist/ClipJet.app: PRESENT (mtime $(stat -f '%Sm' -t '%Y-%m-%d %H:%M:%S' "${app_bin}"))"
        if (( newest_src_epoch > app_mtime )); then
            echo "  [WARN] dist/ClipJet.app is STALE relative to ${newest_src_file} — run ./scripts/build-app.sh"
            tier2_status="BLOCKED"
            tier2_reasons+=("dist/ClipJet.app older than Sources/")
        fi
        if plutil -lint "${app_bundle}/Contents/Info.plist" >/dev/null 2>&1; then
            echo "  Info.plist:       OK"
        else
            echo "  Info.plist:       INVALID"
            tier2_status="BLOCKED"
            tier2_reasons+=("invalid Info.plist")
        fi
        if codesign --verify --deep --strict "${app_bundle}" >/dev/null 2>&1; then
            echo "  codesign:         VALID"
        else
            echo "  codesign:         INVALID"
            tier2_status="BLOCKED"
            tier2_reasons+=("invalid codesign on dist/ClipJet.app")
        fi
    else
        echo "  dist/ClipJet.app: MISSING (run ./scripts/build-app.sh)"
        tier2_status="BLOCKED"
        tier2_reasons+=("dist/ClipJet.app missing")
    fi

    if [[ -x "${cli_bin}" ]]; then
        local cli_mtime
        cli_mtime="$(stat -f '%m' "${cli_bin}")"
        echo "  dist/clipjet-cli: PRESENT (mtime $(stat -f '%Sm' -t '%Y-%m-%d %H:%M:%S' "${cli_bin}"))"
        if (( newest_cli_src_epoch > cli_mtime )); then
            echo "  [WARN] dist/clipjet-cli is STALE relative to ${newest_cli_src_file}"
            if [[ -x "${debug_cli}" ]] && (( "$(stat -f '%m' "${debug_cli}")" >= newest_cli_src_epoch )); then
                echo "  .build/debug/clipjet-cli: FRESH (can pass --cli .build/debug/clipjet-cli)"
            else
                tier1_status="REBUILD_NEEDED"
                tier1_reasons+=("clipjet-cli older than ClipJetCore/ClipJetCLI sources")
            fi
        fi
    elif [[ -x "${debug_cli}" ]]; then
        echo "  dist/clipjet-cli: MISSING (fallback .build/debug/clipjet-cli present)"
    else
        echo "  clipjet-cli:      MISSING (run swift build or ./scripts/build-app.sh)"
        tier1_status="REBUILD_NEEDED"
        tier1_reasons+=("clipjet-cli not built")
    fi
    echo ""

    echo "--- Single-Instance Lock & Running Processes ---"
    local running_pids
    running_pids="$(pgrep -f 'ClipJetApp' || true)"
    if [[ -n "${running_pids}" ]]; then
        echo "  Running ClipJetApp process(es):"
        while IFS= read -r pid; do
            [[ -z "${pid}" ]] && continue
            local cmd lstart
            cmd="$(ps -p "${pid}" -o command= 2>/dev/null || echo unknown)"
            lstart="$(ps -p "${pid}" -o lstart= 2>/dev/null || echo unknown)"
            echo "    PID ${pid} | started: ${lstart} | ${cmd}"
        done <<< "${running_pids}"
        tier2_status="BLOCKED"
        tier2_reasons+=("existing ClipJetApp holds single-instance lock")
    else
        echo "  Running ClipJetApp: none"
    fi
    if [[ -e "${lock_file}" ]]; then
        echo "  Lock file:          ${lock_file} (exists)"
    else
        echo "  Lock file:          ${lock_file} (absent)"
    fi
    echo ""

    echo "--- Permissions & GUI Driver ---"
    local host_ax
    host_ax="$(swift -e 'import ApplicationServices; print(AXIsProcessTrusted())' 2>/dev/null || echo unknown)"
    echo "  Shell AXIsProcessTrusted: ${host_ax}"
    if command -v cua-driver >/dev/null 2>&1; then
        local cua_json
        cua_json="$(cua-driver permissions status --json 2>/dev/null || echo '{}')"
        local cua_ax cua_sr cua_daemon
        cua_ax="$(echo "${cua_json}" | jq -r '.accessibility // "unknown"' 2>/dev/null || echo unknown)"
        cua_sr="$(echo "${cua_json}" | jq -r '.screen_recording // "unknown"' 2>/dev/null || echo unknown)"
        cua_daemon="$(echo "${cua_json}" | jq -r '.daemon_running // "unknown"' 2>/dev/null || echo unknown)"
        echo "  cua-driver daemon=${cua_daemon} accessibility=${cua_ax} screen_recording=${cua_sr}"
        if [[ "${cua_ax}" != "true" || "${cua_sr}" != "true" ]]; then
            tier2_status="BLOCKED"
            tier2_reasons+=("cua-driver missing accessibility or screen_recording")
        fi
    fi
    echo ""

    echo "--- User Store Read-Only Snapshot ---"
    if [[ -f "${live_db}" ]]; then
        local db_uri="file:${live_db}?mode=ro"
        local integrity counts
        integrity="$(sqlite3 "${db_uri}" "PRAGMA quick_check;" 2>/dev/null || echo error)"
        counts="$(sqlite3 "${db_uri}" "SELECT 'items=' || (SELECT COUNT(*) FROM items) || ' pinboards=' || (SELECT COUNT(*) FROM pinboards) || ' paste_stack=' || (SELECT COUNT(*) FROM paste_stack);" 2>/dev/null || echo unavailable)"
        echo "  Path:      ${live_db}"
        echo "  Integrity: ${integrity}"
        echo "  Counts:    ${counts}"
    else
        echo "  Path:      ${live_db} (not created yet)"
    fi
    echo ""

    echo "=== Verdict ==="
    if [[ ${#tier1_reasons[@]} -gt 0 ]]; then
        local joined_t1
        joined_t1="$(printf '; %s' "${tier1_reasons[@]}")"
        echo "TIER1_ISOLATED: ${tier1_status} (${joined_t1#; })"
    else
        echo "TIER1_ISOLATED: ${tier1_status}"
    fi
    if [[ ${#tier2_reasons[@]} -gt 0 ]]; then
        local joined_t2
        joined_t2="$(printf '; %s' "${tier2_reasons[@]}")"
        echo "TIER2_LIVE_GUI: ${tier2_status} (${joined_t2#; })"
    else
        echo "TIER2_LIVE_GUI: ${tier2_status}"
    fi
}

if [[ -n "${EVIDENCE_DIR}" ]]; then
    mkdir -p "${EVIDENCE_DIR}"
    run_doctor | tee "${EVIDENCE_DIR}/doctor.txt"
else
    run_doctor
fi
