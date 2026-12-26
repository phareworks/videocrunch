#!/bin/bash
# Builds VideoCrunch.app, installs it into /Applications (or ~/Applications)
# and the Finder Quick Action into ~/Library/Services/.
set -euo pipefail

SCRIPT_DIR="$(python3 -c 'import os, sys; print(os.path.dirname(os.path.realpath(sys.argv[1])))' "$0")"
MACOS_DIR="$SCRIPT_DIR/macos/VideoCrunch"
APP_BUNDLE="$MACOS_DIR/VideoCrunch.app"
PROJECT_YML="$MACOS_DIR/project.yml"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

read_project_setting() {
    local key="$1" default="$2" val=""
    if [ -f "$PROJECT_YML" ]; then
        val="$(awk -F': *' -v k="$key" '$1 ~ "^[[:space:]]*" k "$" {print $2; exit}' "$PROJECT_YML" | tr -d "[:space:]\"'")"
    fi
    printf '%s' "${val:-$default}"
}

MARKETING_VERSION="$(read_project_setting MARKETING_VERSION 1.0)"
CURRENT_PROJECT_VERSION="$(read_project_setting CURRENT_PROJECT_VERSION 1)"

# Bundle identifier. VIDEOCRUNCH_BUNDLE_ID gives a test build its own, so it
# never shares windows, settings or saved state with the installed app.
BUNDLE_ID="${VIDEOCRUNCH_BUNDLE_ID:-com.videocrunch.app}"

# Where the app goes. VIDEOCRUNCH_INSTALL_DIR overrides it (used for testing).
INSTALL_DIR="${VIDEOCRUNCH_INSTALL_DIR:-/Applications}"
if [ -z "${VIDEOCRUNCH_INSTALL_DIR:-}" ] && [ ! -w "$INSTALL_DIR" ]; then
    INSTALL_DIR="$HOME/Applications"
fi
INSTALLED_APP="$INSTALL_DIR/VideoCrunch.app"

if pgrep -fx "$INSTALLED_APP/Contents/MacOS/VideoCrunch" >/dev/null; then
    echo "⚠️  VideoCrunch läuft gerade. Bitte erst beenden (ein laufender Encode würde"
    echo "   sonst abgebrochen) und das Skript dann noch einmal starten."
    exit 1
fi

echo "🔨 Kompiliere native SwiftUI App..."
mkdir -p "$MACOS_DIR/VideoCrunch.app/Contents/MacOS"
mkdir -p "$MACOS_DIR/VideoCrunch.app/Contents/Resources"

# A Swift package: every file under Sources/ is built, no list to maintain.
# SwiftPM records the deployment target as the SDK version too; macOS then
# treats the app as built for macOS 14 and gives it the old look (no
# current toolbar). Linking with the real SDK version keeps it current.
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
SWIFT_BUILD=(swift build -c release --package-path "$MACOS_DIR"
             -Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker "$SDK_VERSION")
"${SWIFT_BUILD[@]}"
BIN_DIR="$("${SWIFT_BUILD[@]}" --show-bin-path)"
cp "$BIN_DIR/VideoCrunch" \
    "$MACOS_DIR/VideoCrunch.app/Contents/MacOS/VideoCrunch"

rm -rf "$MACOS_DIR/VideoCrunch.app/Contents/Resources/"*.lproj \
       "$MACOS_DIR/VideoCrunch.app/Contents/Resources/VideoCrunch_VideoCrunch.bundle"
if [ -d "$BIN_DIR/VideoCrunch_VideoCrunch.bundle" ]; then
    ditto "$BIN_DIR/VideoCrunch_VideoCrunch.bundle" \
          "$MACOS_DIR/VideoCrunch.app/Contents/Resources/VideoCrunch_VideoCrunch.bundle"
fi
for lproj in "$MACOS_DIR/Sources/VideoCrunch/Resources/"*.lproj; do
    [ -d "$lproj" ] || continue
    ditto "$lproj" "$MACOS_DIR/VideoCrunch.app/Contents/Resources/$(basename "$lproj")"
done

if [ -f "$MACOS_DIR/AppIcon.icns" ]; then
    cp "$MACOS_DIR/AppIcon.icns" "$MACOS_DIR/VideoCrunch.app/Contents/Resources/AppIcon.icns"
fi

python3 - "$MACOS_DIR/VideoCrunch.app/Contents/Info.plist" "$BUNDLE_ID" "$MARKETING_VERSION" "$CURRENT_PROJECT_VERSION" "$SCRIPT_DIR" <<'PY'
import plistlib, sys

out_path, bundle_id, short_ver, build_ver, repo_path = sys.argv[1:6]
plist = {
    "CFBundleExecutable": "VideoCrunch",
    "CFBundleIdentifier": bundle_id,
    "CFBundleDevelopmentRegion": "en",
    "CFBundleLocalizations": [
        "en", "en-GB", "de", "fr", "es", "it",
        "nl", "pl", "pt-PT", "pt-BR", "ja",
    ],
    "CFBundleName": "VideoCrunch",
    "CFBundleIconFile": "AppIcon",
    "CFBundlePackageType": "APPL",
    "CFBundleShortVersionString": short_ver,
    "CFBundleVersion": build_ver,
    "LSMinimumSystemVersion": "14.0",
    "NSHighResolutionCapable": True,
    "LSApplicationCategoryType": "public.app-category.video",
    # Videos and folders can be dropped on the Dock icon and opened with
    # "Öffnen mit". Alternate: never becomes the default app for videos.
    "CFBundleDocumentTypes": [
        {
            "CFBundleTypeName": "Video",
            "CFBundleTypeRole": "Viewer",
            "LSHandlerRank": "Alternate",
            "LSItemContentTypes": ["public.movie"],
        },
        {
            "CFBundleTypeName": "Ordner",
            "CFBundleTypeRole": "Viewer",
            "LSHandlerRank": "Alternate",
            "LSItemContentTypes": ["public.folder"],
        },
    ],
    "VideoCrunchRepoPath": repo_path,
}
with open(out_path, "wb") as f:
    plistlib.dump(plist, f)
PY

echo "📲 Installiere nach $INSTALLED_APP ..."
mkdir -p "$INSTALL_DIR"
STAGE_APP="$INSTALL_DIR/.VideoCrunch.staging.$$.app"
BACKUP_APP="$INSTALL_DIR/.VideoCrunch.backup.$$.app"
cleanup_install() {
    rm -rf "$STAGE_APP"
}
trap cleanup_install EXIT

rm -rf "$STAGE_APP" "$BACKUP_APP"
ditto "$APP_BUNDLE" "$STAGE_APP"

if [ -e "$INSTALLED_APP" ]; then
    mv "$INSTALLED_APP" "$BACKUP_APP"
fi
if mv "$STAGE_APP" "$INSTALLED_APP"; then
    rm -rf "$BACKUP_APP"
else
    if [ -e "$BACKUP_APP" ] && [ ! -e "$INSTALLED_APP" ]; then
        mv "$BACKUP_APP" "$INSTALLED_APP"
    fi
    echo "ERROR: Atomic swap to $INSTALLED_APP failed." >&2
    exit 1
fi

# Only the installed copy should show up under "Öffnen mit" and take drops.
"$LSREGISTER" -u "$APP_BUNDLE" 2>/dev/null || true
# Finder and the Dock cache an app's icon by bundle; without this a rebuilt
# app keeps showing the icon (or the blank placeholder) it was first seen with.
touch "$INSTALLED_APP"
"$LSREGISTER" -f "$INSTALLED_APP" 2>/dev/null || true

echo "📦 Registriere Finder Quick Action..."
SERVICE_DIR="$HOME/Library/Services/videocrunch.workflow/Contents"
mkdir -p "$SERVICE_DIR"

python3 - "$SERVICE_DIR/document.wflow" "$SERVICE_DIR/Info.plist" "$INSTALLED_APP" <<'PY'
import plistlib, shlex, sys

wflow_path, info_path, installed_app = sys.argv[1:4]
cmd_str = f'open -a {shlex.quote(installed_app)} -- "$@"'

wflow = {
    "AMApplicationBuild": "521",
    "AMApplicationVersion": "2.10",
    "AMDocumentVersion": "2",
    "actions": [
        {
            "action": {
                "AMAccepts": {
                    "Container": "List",
                    "Optional": False,
                    "Types": ["com.apple.cocoa.string"],
                },
                "ActionBundlePath": "/System/Library/Automator/Run Shell Script.action",
                "ActionName": "Run Shell Script",
                "ActionParameters": {
                    "COMMAND_STRING": cmd_str,
                    "inputMethod": 1,
                    "shell": "/bin/bash",
                },
                "BundleIdentifier": "com.apple.RunShellScript",
                "CFBundleVersion": "2.0.3",
            }
        }
    ],
    "workflowMetaData": {
        "applicationBundleID": "com.apple.finder",
        "applicationBundleIDsByPath": {
            "/System/Library/CoreServices/Finder.app": "com.apple.finder",
        },
        "applicationPath": "/System/Library/CoreServices/Finder.app",
        "applicationPaths": ["/System/Library/CoreServices/Finder.app"],
        "inputTypeIdentifier": "com.apple.Automator.fileSystemObject",
        "outputTypeIdentifier": "com.apple.Automator.nothing",
        "presentationMode": 15,
        "processesInput": False,
        "serviceApplicationBundleID": "com.apple.finder",
        "serviceApplicationPath": "/System/Library/CoreServices/Finder.app",
        "serviceInputTypeIdentifier": "com.apple.Automator.fileSystemObject",
        "serviceOutputTypeIdentifier": "com.apple.Automator.nothing",
        "serviceProcessesInput": False,
        "systemImageName": "NSActionTemplate",
        "useAutomaticInputType": False,
        "workflowTypeIdentifier": "com.apple.Automator.servicesMenu",
    },
}
with open(wflow_path, "wb") as f:
    plistlib.dump(wflow, f)

info = {
    "NSServices": [
        {
            "NSBackgroundColorName": "background",
            "NSIconName": "NSActionTemplate",
            "NSMenuItem": {"default": "VideoCrunch"},
            "NSMessage": "runWorkflowAsService",
            "NSRequiredContext": {
                "NSApplicationIdentifier": "com.apple.finder",
            },
            "NSSendFileTypes": ["public.folder", "public.movie"],
        }
    ]
}
with open(info_path, "wb") as f:
    plistlib.dump(info, f)
PY

/System/Library/CoreServices/pbs -flush 2>/dev/null || true

echo "✅ Fertig! VideoCrunch ist installiert: $INSTALLED_APP"
echo "   Ins Dock: die App aus dem Programme-Ordner ins Dock ziehen."
echo "   Starten: Videos oder Ordner aufs Dock-Symbol ziehen, oder"
echo "   Rechtsklick auf Datei/Ordner → Schnellaktionen → videocrunch"
