#!/bin/bash
# videocrunch — folder scan and encode wizard.
#
#   bash crunch.sh ~/Videos              scan the folder, mark what to encode
#   bash crunch.sh ~/Videos/clip.mp4     encode a single file
#   bash crunch.sh ~/Videos --audio-mode standard
set -u

SOURCE="${BASH_SOURCE[0]}"
while [[ -h "$SOURCE" ]]; do
    DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
    SOURCE="$(readlink "$SOURCE")"
    [[ "$SOURCE" != /* ]] && SOURCE="$DIR/$SOURCE"
done
SCRIPT_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"

G='\033[0;32m'; BG='\033[1;32m'; Y='\033[0;33m'; R='\033[0;31m'; NC='\033[0m'

usage() {
    echo -e "${Y}Usage: bash crunch.sh <Ordner|Datei> [Optionen]${NC}"
    echo "  Ordner   scannt rekursiv mit scan.py"
    echo "  Datei    optimiert eine einzelne Datei mit videocrunch.py"
    echo "  -h, --help  zeigt diese Hilfe"
}

TARGET=""
FORWARD_ARGS=()
JSON_MODE=0
END_OF_FLAGS=0

for arg in "$@"; do
    if [[ "$END_OF_FLAGS" -eq 0 ]]; then
        case "$arg" in
            -h|--help)
                usage
                exit 0
                ;;
            --json)
                JSON_MODE=1
                FORWARD_ARGS+=("$arg")
                continue
                ;;
            --)
                END_OF_FLAGS=1
                FORWARD_ARGS+=("$arg")
                continue
                ;;
            -*)
                FORWARD_ARGS+=("$arg")
                continue
                ;;
        esac
    fi
    if [[ -z "$TARGET" ]]; then
        TARGET="$arg"
    else
        FORWARD_ARGS+=("$arg")
    fi
done

if [[ -z "$TARGET" ]]; then
    usage >&2
    exit 1
fi

PYTHON="$SCRIPT_DIR/.venv/bin/python3"
[[ -x "$PYTHON" ]] || PYTHON="python3"

if ! command -v ffprobe >/dev/null 2>&1; then
    echo -e "${R}ffprobe nicht gefunden. Bitte ffmpeg installieren (brew install ffmpeg).${NC}" >&2
    exit 1
fi

if [[ "$JSON_MODE" -eq 0 ]]; then
    echo -e "${BG}═══════════════════════════════════════════${NC}"
    echo -e "${BG}  🎬 videocrunch${NC}"
    echo -e "${BG}═══════════════════════════════════════════${NC}"
    # The Python tools print their own, more specific header from here on.
fi

if [[ -d "$TARGET" ]]; then
    exec "$PYTHON" "$SCRIPT_DIR/scan.py" "$TARGET" "${FORWARD_ARGS[@]}"
elif [[ -f "$TARGET" ]]; then
    exec "$PYTHON" "$SCRIPT_DIR/videocrunch.py" "$TARGET" "${FORWARD_ARGS[@]}"
else
    echo -e "${R}Nicht gefunden: $TARGET${NC}" >&2
    exit 1
fi
