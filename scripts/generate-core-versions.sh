#!/bin/sh
set -eu

if [ "$#" -ne 3 ]; then
    echo "Usage: $0 <stable_cargo_lock> <preview_cargo_lock> <output_swift_path>" >&2
    exit 1
fi

STABLE_LOCK="$1"
PREVIEW_LOCK="$2"
OUTPUT_SWIFT="$3"

extract_easytier_metadata() {
    lock_file="$1"
    if [ ! -f "$lock_file" ]; then
        echo "Error: Cargo.lock not found: $lock_file" >&2
        exit 1
    fi

    result="$(awk '
        /^\[\[package\]\]/ {
            if (is_easytier && version != "") {
                exit
            }
            in_pkg = 1
            is_easytier = 0
            version = ""
            commit = ""
            next
        }
        in_pkg && /^name = "easytier"$/ {
            is_easytier = 1
            next
        }
        in_pkg && is_easytier && /^version = "/ {
            v = $0
            sub(/^version = "/, "", v)
            sub(/"$/, "", v)
            version = v
            next
        }
        in_pkg && is_easytier && /^source = "git\+[^"]*#[0-9a-fA-F]+"$/ {
            c = $0
            sub(/^source = "git\+[^"]*#/, "", c)
            sub(/"$/, "", c)
            commit = substr(c, 1, 8)
            next
        }
        END {
            if (version != "") {
                printf "%s\t%s\n", version, commit
            }
        }
    ' "$lock_file")"

    if [ -z "$result" ]; then
        echo "Error: Could not find easytier version in $lock_file" >&2
        exit 1
    fi

    printf '%s' "$result"
}

format_optional_swift_string() {
    val="$1"
    if [ -z "$val" ]; then
        printf 'nil'
    else
        printf '"%s"' "$val"
    fi
}

STABLE_META="$(extract_easytier_metadata "$STABLE_LOCK")"
STABLE_VERSION="${STABLE_META%%	*}"
STABLE_COMMIT="${STABLE_META#*	}"
if [ "$STABLE_COMMIT" = "$STABLE_META" ]; then
    STABLE_COMMIT=""
fi

PREVIEW_META="$(extract_easytier_metadata "$PREVIEW_LOCK")"
PREVIEW_VERSION="${PREVIEW_META%%	*}"
PREVIEW_COMMIT="${PREVIEW_META#*	}"
if [ "$PREVIEW_COMMIT" = "$PREVIEW_META" ]; then
    PREVIEW_COMMIT=""
fi

STABLE_COMMIT_LITERAL="$(format_optional_swift_string "$STABLE_COMMIT")"
PREVIEW_COMMIT_LITERAL="$(format_optional_swift_string "$PREVIEW_COMMIT")"

mkdir -p "$(dirname "$OUTPUT_SWIFT")"

cat > "$OUTPUT_SWIFT" <<EOF
// Generated from Core/Cargo.lock and CorePreview/Cargo.lock. Do not edit.
enum EasyTierGeneratedCoreVersions {
    static let stable = "$STABLE_VERSION"
    static let stableCommit: String? = $STABLE_COMMIT_LITERAL
    static let preview = "$PREVIEW_VERSION"
    static let previewCommit: String? = $PREVIEW_COMMIT_LITERAL
}
EOF
