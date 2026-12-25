#!/usr/bin/env bash
set -euo pipefail

# Tier-1 isolated end-to-end verification for ClipJet CLI, SQLite/FTS5/Blob storage,
# backup export/import roundtrip, and stdio JSON-RPC 2.0 MCP server.
# Uses fresh temp --storage directories; never touches ~/Library/Application Support/ClipJet
# or NSPasteboard.general.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../../../.." && pwd)"
EVIDENCE_DIR="${CLIPJET_EVIDENCE_DIR:-/tmp/clipjet-verify-evidence/$(date +%Y%m%d-%H%M%S)}"
CLI_BIN=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --evidence-dir)
            EVIDENCE_DIR="${2:-}"
            shift 2
            ;;
        --cli)
            CLI_BIN="${2:-}"
            shift 2
            ;;
        -h|--help)
            echo "Usage: $0 [--evidence-dir <dir>] [--cli <path-to-clipjet-cli>]"
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

if [[ -z "${CLI_BIN}" ]]; then
    if [[ -x "${REPO_ROOT}/.build/debug/clipjet-cli" ]]; then
        CLI_BIN="${REPO_ROOT}/.build/debug/clipjet-cli"
    elif [[ -x "${REPO_ROOT}/dist/clipjet-cli" ]]; then
        CLI_BIN="${REPO_ROOT}/dist/clipjet-cli"
    else
        echo "Error: clipjet-cli binary not found. Run 'swift build' or './scripts/build-app.sh' first." >&2
        exit 1
    fi
fi

if [[ ! -x "${CLI_BIN}" ]]; then
    echo "Error: CLI binary not executable: ${CLI_BIN}" >&2
    exit 1
fi

mkdir -p "${EVIDENCE_DIR}"

STORAGE_A="$(mktemp -d /tmp/clipjet-verify-storage-a-XXXXXX)"
STORAGE_B="$(mktemp -d /tmp/clipjet-verify-storage-b-XXXXXX)"
STATE_FILE="${EVIDENCE_DIR}/state.env"
cat > "${STATE_FILE}" <<EOF
EVIDENCE_DIR="${EVIDENCE_DIR}"
CLI_BIN="${CLI_BIN}"
TEMP_STORAGE_DIRS=("${STORAGE_A}" "${STORAGE_B}")
EOF

STEPS_LOG="${EVIDENCE_DIR}/cli-steps.log"
SQLITE_EVIDENCE="${EVIDENCE_DIR}/sqlite-evidence.txt"
MCP_RESPONSES="${EVIDENCE_DIR}/mcp-responses.ndjson"
BACKUP_JSON="${EVIDENCE_DIR}/backup.json"
SUMMARY_JSON="${EVIDENCE_DIR}/summary.json"

log_step() {
    echo "[$(date '+%H:%M:%S')] $*" | tee -a "${STEPS_LOG}"
}

: > "${STEPS_LOG}"
log_step "Using CLI binary: ${CLI_BIN}"
log_step "Isolated storage A: ${STORAGE_A}"
log_step "Isolated storage B: ${STORAGE_B}"

# 1. Capture diverse payload types (text/ZH, code, URL, color, >64KB blob-offloaded text)
CODE_ID="$("${CLI_BIN}" --storage "${STORAGE_A}" --json add 'func verifyClipJet() -> Bool { return true }' | jq -r '.id')"
URL_ID="$("${CLI_BIN}" --storage "${STORAGE_A}" --json add 'https://clipjet.local/verify?mode=e2e' | jq -r '.id')"
COLOR_ID="$("${CLI_BIN}" --storage "${STORAGE_A}" --json add '#10B981' | jq -r '.id')"
ZH_ID="$("${CLI_BIN}" --storage "${STORAGE_A}" --json add '剪贴板中文检索验证记录 alpha-token' | jq -r '.id')"

# Construct a >70KB UTF-8 payload with a unique tail marker beyond SQLiteDatabase.maxInlineTextBytes (65,536 bytes).
TAIL_MARKER="VERIFY_OVER_64KB_TAIL_MARKER_98765"
BIG_JSON="$(printf '%070000d\n%s' 0 "${TAIL_MARKER}" | "${CLI_BIN}" --storage "${STORAGE_A}" --json add -)"
BIG_ID="$(echo "${BIG_JSON}" | jq -r '.id')"
BIG_BLOB_HASH="$(echo "${BIG_JSON}" | jq -r '.textBlobHash // empty')"

log_step "Captured IDs: code=${CODE_ID} url=${URL_ID} color=${COLOR_ID} zh=${ZH_ID} big=${BIG_ID} bigBlobHash=${BIG_BLOB_HASH}"

[[ -n "${BIG_BLOB_HASH}" ]] || { echo "FAIL: >64KB item did not offload textBlobHash" >&2; exit 1; }

# 2. Pin items to a newly created board
"${CLI_BIN}" --storage "${STORAGE_A}" --json pin "${CODE_ID}" "VerifyBoard" >> "${STEPS_LOG}"
"${CLI_BIN}" --storage "${STORAGE_A}" --json pin "${BIG_ID}" "VerifyBoard" >> "${STEPS_LOG}"
BOARDS_JSON="$("${CLI_BIN}" --storage "${STORAGE_A}" --json boards)"
BOARD_COUNT="$(echo "${BOARDS_JSON}" | jq -r '.[0].itemCount')"
[[ "${BOARD_COUNT}" == "2" ]] || { echo "FAIL: expected VerifyBoard itemCount=2, got ${BOARD_COUNT}" >&2; exit 1; }
log_step "Pinned 2 items to VerifyBoard (verified boards.itemCount=${BOARD_COUNT})"

# 3. Verify search directives (type:code, is:pinned, Chinese substring) & full >64KB materialization
CODE_SEARCH_COUNT="$("${CLI_BIN}" --storage "${STORAGE_A}" --json search "type:code verifyClipJet" | jq 'length')"
PINNED_SEARCH_COUNT="$("${CLI_BIN}" --storage "${STORAGE_A}" --json search "is:pinned" | jq 'length')"
ZH_SEARCH_COUNT="$("${CLI_BIN}" --storage "${STORAGE_A}" --json search "中文检索" | jq 'length')"
BIG_GET_JSON="$("${CLI_BIN}" --storage "${STORAGE_A}" --json get "${BIG_ID}")"
BIG_CONTAINS_TAIL="$(echo "${BIG_GET_JSON}" | jq -r --arg m "${TAIL_MARKER}" '.plainText | contains($m)')"

[[ "${CODE_SEARCH_COUNT}" == "1" ]] || { echo "FAIL: type:code search expected 1, got ${CODE_SEARCH_COUNT}" >&2; exit 1; }
[[ "${PINNED_SEARCH_COUNT}" == "2" ]] || { echo "FAIL: is:pinned search expected 2, got ${PINNED_SEARCH_COUNT}" >&2; exit 1; }
[[ "${ZH_SEARCH_COUNT}" == "1" ]] || { echo "FAIL: Chinese search expected 1, got ${ZH_SEARCH_COUNT}" >&2; exit 1; }
[[ "${BIG_CONTAINS_TAIL}" == "true" ]] || { echo "FAIL: get <big_id> did not return full >64KB tail marker" >&2; exit 1; }
log_step "Search & full-blob get assertions passed (code=${CODE_SEARCH_COUNT}, pinned=${PINNED_SEARCH_COUNT}, zh=${ZH_SEARCH_COUNT}, tail=${BIG_CONTAINS_TAIL})"

# 4. Cross-check real SQLite tables and on-disk blob file directly (anti-lying proof)
DB_A="${STORAGE_A}/clipjet.sqlite"
{
    echo "=== SQLite Evidence (${DB_A}) ==="
    sqlite3 -header -column "file:${DB_A}?mode=ro" "SELECT id, type, char_count, text_blob_hash, source_app FROM items ORDER BY id ASC;"
    echo ""
    echo "=== Pinboards & Membership ==="
    sqlite3 -header -column "file:${DB_A}?mode=ro" "SELECT p.id, p.name, COUNT(pi.item_id) AS member_count FROM pinboards p LEFT JOIN pinboard_items pi ON p.id = pi.pinboard_id GROUP BY p.id;"
    echo ""
    echo "=== FTS5 Row Count & Paste Stack Count ==="
    sqlite3 "file:${DB_A}?mode=ro" "SELECT 'items_fts=' || COUNT(*) FROM items_fts;"
    sqlite3 "file:${DB_A}?mode=ro" "SELECT 'paste_stack=' || COUNT(*) FROM paste_stack;"
    echo ""
    echo "=== On-Disk Blobs ==="
    find "${STORAGE_A}/blobs" -type f -exec ls -lh {} +
} > "${SQLITE_EVIDENCE}"

BLOB_FILE_MATCH="$(find "${STORAGE_A}/blobs" -name "${BIG_BLOB_HASH}*" -type f | wc -l | tr -d ' ')"
[[ "${BLOB_FILE_MATCH}" -ge 1 ]] || { echo "FAIL: blob file for ${BIG_BLOB_HASH} missing on disk" >&2; exit 1; }
log_step "Direct SQLite & blob-store cross-check passed (${BLOB_FILE_MATCH} blob file found)"

# 5. Export backup from storage A and import into clean storage B
"${CLI_BIN}" --storage "${STORAGE_A}" --json export "${BACKUP_JSON}" >> "${STEPS_LOG}"
IMPORT_COUNT="$("${CLI_BIN}" --storage "${STORAGE_B}" --json import "${BACKUP_JSON}" | jq -r '.count')"
STATS_B_JSON="$("${CLI_BIN}" --storage "${STORAGE_B}" --json stats)"
TOTAL_B="$(echo "${STATS_B_JSON}" | jq -r '.totalItems')"
PINNED_B="$(echo "${STATS_B_JSON}" | jq -r '.pinnedItems')"
[[ "${IMPORT_COUNT}" == "5" && "${TOTAL_B}" == "5" && "${PINNED_B}" == "2" ]] || {
    echo "FAIL: backup roundtrip mismatch (imported=${IMPORT_COUNT}, totalB=${TOTAL_B}, pinnedB=${PINNED_B})" >&2
    exit 1
}
log_step "Backup export/import roundtrip passed (imported=${IMPORT_COUNT}, totalB=${TOTAL_B}, pinnedB=${PINNED_B})"

# 6. Drive real stdio JSON-RPC 2.0 MCP server (including notification silence check)
cat <<EOF | "${CLI_BIN}" --storage "${STORAGE_A}" mcp > "${MCP_RESPONSES}"
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","id":2,"method":"ping"}
{"jsonrpc":"2.0","id":3,"method":"tools/list"}
{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"clipjet_stats","arguments":{}}}
{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"clipjet_search","arguments":{"query":"中文检索","limit":5}}}
{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"clipjet_get","arguments":{"id":${BIG_ID}}}}
EOF

MCP_LINE_COUNT="$(wc -l < "${MCP_RESPONSES}" | tr -d ' ')"
[[ "${MCP_LINE_COUNT}" == "6" ]] || {
    echo "FAIL: expected exactly 6 JSON-RPC responses (notifications must stay silent), got ${MCP_LINE_COUNT}" >&2
    exit 1
}
MCP_INIT_VER="$(jq -r 'select(.id==1) | .result.protocolVersion' "${MCP_RESPONSES}")"
MCP_LIST_CNT="$(jq -r 'select(.id==3) | .result.tools | length' "${MCP_RESPONSES}")"
MCP_STAT_CNT="$(jq -r 'select(.id==4) | .result.content[0].text | fromjson | .totalItems' "${MCP_RESPONSES}")"
MCP_SRCH_CNT="$(jq -r 'select(.id==5) | .result.content[0].text | fromjson | length' "${MCP_RESPONSES}")"
MCP_GET_TAIL="$(jq -r --arg m "${TAIL_MARKER}" 'select(.id==6) | .result.content[0].text | fromjson | .plainText | contains($m)' "${MCP_RESPONSES}")"

[[ "${MCP_INIT_VER}" == "2024-11-05" && "${MCP_LIST_CNT}" == "5" && "${MCP_STAT_CNT}" == "5" && "${MCP_SRCH_CNT}" == "1" && "${MCP_GET_TAIL}" == "true" ]] || {
    echo "FAIL: MCP assertion failed (ver=${MCP_INIT_VER}, tools=${MCP_LIST_CNT}, stats=${MCP_STAT_CNT}, search=${MCP_SRCH_CNT}, tail=${MCP_GET_TAIL})" >&2
    exit 1
}
log_step "MCP JSON-RPC 2.0 verification passed (6 responses, 5 tools, stats=${MCP_STAT_CNT}, search=${MCP_SRCH_CNT}, blobTail=${MCP_GET_TAIL})"

jq -n \
    --arg status "PASS" \
    --arg cli "${CLI_BIN}" \
    --arg evidenceDir "${EVIDENCE_DIR}" \
    --argjson totalItems "${TOTAL_B}" \
    --argjson pinnedItems "${PINNED_B}" \
    --argjson mcpTools "${MCP_LIST_CNT}" \
    '{
        status: $status,
        tier: "tier1-isolated-cli-mcp",
        cliBinary: $cli,
        evidenceDir: $evidenceDir,
        checks: {
            captureAndBlobOffload: true,
            pinboardsAndSearchDirectives: true,
            sqliteAndDiskBlobCrossCheck: true,
            backupExportImportRoundtrip: true,
            mcpStdioJsonRpc: true
        },
        counts: {
            totalItems: $totalItems,
            pinnedItems: $pinnedItems,
            mcpTools: $mcpTools
        },
        skippedLiveGuiChecks: [
            "Real WindowServer CGEvent Cmd+V paste into third-party app",
            "macOS TCC Accessibility binding for ad-hoc re-signed dist/ClipJet.app",
            "Live Carbon hotkey contention with other host apps",
            "Physical multi-monitor unplug/replug frame clamping"
        ]
    }' > "${SUMMARY_JSON}"

log_step "Tier-1 isolated CLI/MCP verification PASSED. Evidence saved to ${EVIDENCE_DIR}"
cat "${SUMMARY_JSON}"
