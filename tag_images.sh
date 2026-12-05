#!/bin/bash

# Script to tag and push RDR container images for a release
# This script should be run BEFORE create_rdr_release.sh

set -e

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Function to print colored messages
print_info() {
    echo -e "${BLUE}[INFO]${NC} $1"
}

print_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1"
}

print_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

print_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

# Function to display usage
usage() {
    cat << EOF
Usage: $0 [OPTIONS]

Tag and push RDR container images to Quay.io for a release.

OPTIONS:
    -t, --tag TAG_NAME         Release tag name (required, e.g., release-4.17)
    -m, --method METHOD        Tagging method: docker, podman, or skopeo (default: skopeo)
    -a, --authfile FILE        Path to authentication file for skopeo (optional)
    --insecure-policy          Skip signature verification (for skopeo)
    -f, --force                Overwrite an existing :TAG that points at a DIFFERENT
                               digest. Without this, the script refuses to clobber a
                               mismatching tag. A tag already at the source digest is
                               always skipped (no-op), with or without --force.
    -p, --precheck             Run read-only checks and EXIT (make no changes): verify
                               each source image exists, and classify each target
                               :TAG as NEW / SKIP (already current) / CONFLICT
                               (exists, different digest). Exit 1 if anything would
                               block a real run.
    --no-precheck              Skip the automatic precheck that otherwise runs before
                               any tagging as a safety gate.
    -d, --dry-run              Show what would be done without making changes
    -r, --rollback             Undo a previous run for this tag: restore each :TAG to the
                               digest it had before (or remove it if it did not exist).
                               Uses the backup in .release-backups/TAG.txt
    -h, --help                 Show this help message

EXAMPLES:
    $0 -t release-4.17
    $0 --tag release-4.17 --method docker
    $0 -t release-4.17 -a ~/.docker/config.json
    $0 -t release-4.17 --insecure-policy
    $0 -t release-4.17 -d
    $0 -t release-4.17 -f
    $0 -t release-4.17 --precheck
    $0 -t release-4.17 --rollback
    $0 -t release-4.17 --rollback -d

ROLLBACK:
    Before overwriting any :TAG, the script records its current digest in
    .release-backups/TAG.txt (not committed; the first run's state is kept).
    --rollback re-points each tag at the recorded digest and keeps the backup as
    .release-backups/TAG.txt.rolled-back. Tags that did not
    exist before are removed through the Quay API when QUAY_API_TOKEN is set
    (OAuth token with repo:write); otherwise they are listed for manual removal.
    A previous digest can only be restored while Quay still holds that manifest
    (see the repository's time-machine / garbage-collection policy).

DESCRIPTION:
    This script tags all container images used by the rdr/ workloads for a
    release. Images are sourced by their PINNED DIGEST (the immutable source of
    truth), not the moving :latest tag, so :release-X always matches exactly what
    master tested. It detects:
      - Container images from kustomize 'images:' blocks (name + digest)
      - VM containerDisk images from 'url: docker://' fields (digest-pinned)

    The script preserves multi-architecture manifests using:
      - skopeo: Uses --all flag to explicitly copy all architectures
      - docker/podman: Preserves multi-arch by default

    Auto-detected images (example):
      - quay.io/ocsci/rdr-ocs-workload@sha256:... → :release-4.17
      - quay.io/ocsci/filebrowser@sha256:...      → :release-4.17
      - quay.io/ocsci/cirros-dd@sha256:...         → :release-4.17 (VM image)
      - quay.io/ocsci/mongodb_rdr@sha256:...       → :release-4.17
      - And more...

NOTES:
    - Run this script BEFORE create_rdr_release.sh
    - Ensure you have push permissions to Quay repositories
    - Skopeo method is recommended (fastest, no local pull required)
    - Multi-arch images are fully preserved with all architectures

AUTHENTICATION:
    By default, skopeo uses cached credentials from previous logins:
      skopeo login quay.io

    You can also specify a custom auth file:
      $0 -t release-4.17 -a ~/.docker/config.json
      $0 -t release-4.17 -a \${XDG_RUNTIME_DIR}/containers/auth.json

TROUBLESHOOTING:
    If you get "Error loading trust policy" with skopeo, use:
      $0 -t release-4.17 --insecure-policy

    This skips signature verification (safe for internal registries like Quay.io)

EOF
    exit 1
}

# Parse command line arguments
RELEASE_TAG=""
METHOD="skopeo"
AUTHFILE=""
INSECURE_POLICY=false
DRY_RUN=false
ROLLBACK=false
FORCE=false
PRECHECK_ONLY=false
NO_PRECHECK=false

while [[ $# -gt 0 ]]; do
    case $1 in
        -t|--tag)
            RELEASE_TAG="$2"
            shift 2
            ;;
        -m|--method)
            METHOD="$2"
            shift 2
            ;;
        -a|--authfile)
            AUTHFILE="$2"
            shift 2
            ;;
        --insecure-policy)
            INSECURE_POLICY=true
            shift
            ;;
        -d|--dry-run)
            DRY_RUN=true
            shift
            ;;
        -f|--force)
            FORCE=true
            shift
            ;;
        -p|--precheck)
            PRECHECK_ONLY=true
            shift
            ;;
        --no-precheck)
            NO_PRECHECK=true
            shift
            ;;
        -r|--rollback)
            ROLLBACK=true
            shift
            ;;
        -h|--help)
            usage
            ;;
        *)
            print_error "Unknown option: $1"
            usage
            ;;
    esac
done

# Validate release tag
if [[ -z "$RELEASE_TAG" ]]; then
    print_error "Release tag is required!"
    usage
fi

# Prevent using reserved names
if [[ "$RELEASE_TAG" == "latest" ]]; then
    print_error "Cannot use 'latest' as release tag!"
    print_info "'latest' is the tag being replaced, not a valid release name."
    print_info "Use a semantic release tag like: release-4.17, release-4.18, etc."
    exit 1
fi

if [[ "$RELEASE_TAG" == "master" || "$RELEASE_TAG" == "main" ]]; then
    print_error "Cannot use 'master' or 'main' as release tag!"
    print_info "These are reserved for main development branches."
    print_info "Use a release tag name like: release-4.17, release-4.18, etc."
    exit 1
fi

# Enforce that release tag must start with "release-"
if [[ ! "$RELEASE_TAG" =~ ^release- ]]; then
    print_error "Release tag must start with 'release-'"
    print_info "Current value: $RELEASE_TAG"
    print_info "Valid examples: release-4.17, release-4.18, release-5.0, etc."
    exit 1
fi

# Validate method
if [[ "$METHOD" != "docker" && "$METHOD" != "podman" && "$METHOD" != "skopeo" ]]; then
    print_error "Invalid method: $METHOD. Must be docker, podman, or skopeo"
    exit 1
fi

# Check if the tool is available
if ! command -v "$METHOD" &> /dev/null; then
    print_error "$METHOD is not installed or not in PATH"
    exit 1
fi

# Validate authfile if provided
if [[ -n "$AUTHFILE" ]]; then
    if [[ ! -f "$AUTHFILE" ]]; then
        print_error "Authentication file not found: $AUTHFILE"
        exit 1
    fi
    if [[ "$METHOD" != "skopeo" ]]; then
        print_warning "Authentication file is only supported with skopeo method"
        print_info "Ignoring --authfile option"
        AUTHFILE=""
    fi
fi

# Rollback support: previous state of each :TAG is recorded before it is overwritten.
BACKUP_DIR=".release-backups"
BACKUP_FILE="${BACKUP_DIR}/${RELEASE_TAG}.txt"

SKOPEO_GLOBAL=""
[[ "$INSECURE_POLICY" == "true" ]] && SKOPEO_GLOBAL="--insecure-policy"
SKOPEO_AUTH=""
[[ -n "$AUTHFILE" ]] && SKOPEO_AUTH="--authfile $AUTHFILE"

# Compute the sha256 of a file, using whichever tool is available (sha256sum on
# Linux, shasum on macOS). Echoes the bare hex digest.
sha256_of_file() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        shasum -a 256 "$1" | awk '{print $1}'
    fi
}

# Echo the manifest digest currently behind image:RELEASE_TAG, or "NONE" if the tag
# does not exist. Returns 1 (and prints to stderr) if the current state cannot be
# determined, so the caller can skip the image to stay recoverable.
#
# Uses `inspect --raw` and hashes the manifest bytes ourselves. This is platform
# agnostic: `inspect --format '{{.Digest}}'` tries to resolve a multi-arch index to
# the host platform and FAILS on hosts whose arch/os is not in the index (e.g.
# macOS/arm64 against a linux-only index), which would otherwise break detection.
get_current_tag_digest() {
    local image=$1 tmp err digest msg
    tmp=$(mktemp)
    err=$(mktemp)
    if skopeo $SKOPEO_GLOBAL inspect $SKOPEO_AUTH --raw "docker://${image}:${RELEASE_TAG}" >"$tmp" 2>"$err"; then
        digest=$(sha256_of_file "$tmp")
        rm -f "$tmp" "$err"
        if [[ -z "$digest" ]]; then
            print_error "Could not compute current digest of ${image}:${RELEASE_TAG}" >&2
            return 1
        fi
        echo "sha256:${digest}"
    else
        msg=$(cat "$err")
        rm -f "$tmp" "$err"
        if echo "$msg" | grep -qiE "manifest unknown|not found|name unknown"; then
            echo "NONE"
        else
            print_error "Cannot read current state of ${image}:${RELEASE_TAG}: $msg" >&2
            return 1
        fi
    fi
}

# Return 0 if the given full image ref (image + @sha256:... or :tag) exists on the
# registry, 1 otherwise. Uses --raw so it is platform agnostic for multi-arch indexes.
source_exists() {
    local ref=$1
    skopeo $SKOPEO_GLOBAL inspect $SKOPEO_AUTH --raw "docker://${ref}" >/dev/null 2>&1
}

# Read-only precheck: verify every source image exists and classify each target
# :RELEASE_TAG as NEW / SKIP (already current) / CONFLICT (exists, different digest).
# Makes no changes. Returns 0 if a real run could proceed cleanly, 1 if blocked.
# Relies on image_names / image_source_refs being populated by the scan.
run_precheck() {
    if ! command -v skopeo &>/dev/null; then
        print_error "skopeo is required for precheck"
        return 1
    fi
    print_info "Precheck for :${RELEASE_TAG} (read-only, no changes will be made)"
    echo ""
    printf "  %-40s %-9s %s\n" "IMAGE" "SOURCE" "TARGET :${RELEASE_TAG}"
    printf "  %-40s %-9s %s\n" "-----" "------" "-----------"

    local missing=0 conflicts=0 unknown=0 newc=0 skipc=0
    local i image src_ref src_state tgt_state cur short
    for ((i=0; i<${#image_names[@]}; i++)); do
        image="${image_names[$i]}"
        src_ref="${image_source_refs[$i]}"

        if source_exists "${image}${src_ref}"; then
            src_state="OK"
        else
            src_state="MISSING"
            missing=$((missing + 1))
        fi

        if cur=$(get_current_tag_digest "$image" 2>/dev/null); then
            if [[ "$cur" == "NONE" ]]; then
                tgt_state="NEW"
                newc=$((newc + 1))
            elif [[ "$src_ref" == @sha256:* && "$cur" == "${src_ref#@}" ]]; then
                tgt_state="SKIP (already current)"
                skipc=$((skipc + 1))
            else
                tgt_state="CONFLICT (needs --force)"
                conflicts=$((conflicts + 1))
            fi
        else
            tgt_state="UNKNOWN (read error)"
            unknown=$((unknown + 1))
        fi

        short="${image#quay.io/ocsci/}"
        printf "  %-40s %-9s %s\n" "$short" "$src_state" "$tgt_state"
    done

    echo ""
    print_info "Summary: new=$newc  skip=$skipc  conflict=$conflicts  missing-source=$missing  unknown=$unknown"

    local blocking=0
    if [[ $missing -gt 0 ]]; then
        print_error "$missing source image(s) missing on the registry — cannot be tagged."
        blocking=1
    fi
    if [[ $unknown -gt 0 ]]; then
        print_error "$unknown target tag(s) could not be read — resolve before running."
        blocking=1
    fi
    if [[ $conflicts -gt 0 && "$FORCE" != "true" ]]; then
        print_warning "$conflicts tag(s) already exist with a different digest; they will be refused without --force."
        blocking=1
    elif [[ $conflicts -gt 0 && "$FORCE" == "true" ]]; then
        print_warning "$conflicts tag(s) will be OVERWRITTEN because --force is set."
    fi

    if [[ $blocking -ne 0 ]]; then
        return 1
    fi
    print_success "Precheck passed — a real run would proceed cleanly."
    return 0
}

# Record the pre-overwrite state of image:RELEASE_TAG for rollback. $2 is the current
# digest (or "NONE") as returned by get_current_tag_digest. An entry from an earlier
# run is never overwritten, so the backup always holds the state from before the first
# release attempt.
record_previous_tag() {
    local image=$1 current=$2
    mkdir -p "$BACKUP_DIR"
    if grep -q "^${image}|" "$BACKUP_FILE" 2>/dev/null; then
        return 0
    fi
    if [[ "$current" == "NONE" ]]; then
        echo "${image}|NONE" >> "$BACKUP_FILE"
    else
        print_warning "Tag ${image}:${RELEASE_TAG} already exists (${current}); it will be overwritten. Previous digest saved for rollback."
        echo "${image}|${current}" >> "$BACKUP_FILE"
    fi
}

run_rollback() {
    if [[ ! -f "$BACKUP_FILE" ]]; then
        print_error "No backup found at $BACKUP_FILE - nothing to roll back."
        print_info "Backups are created by tag_images.sh on this machine, from the repository root."
        print_info "Manual alternative: restore the tag from the Quay UI tag history."
        exit 1
    fi
    if ! command -v skopeo &>/dev/null; then
        print_error "skopeo is required for rollback"
        exit 1
    fi

    print_info "Rollback plan for tag :${RELEASE_TAG} (from $BACKUP_FILE):"
    while IFS='|' read -r img prev; do
        [[ -z "$img" ]] && continue
        if [[ "$prev" == "NONE" ]]; then
            echo "  - ${img}:${RELEASE_TAG}  → remove (did not exist before)"
        else
            echo "  - ${img}:${RELEASE_TAG}  → restore to @${prev}"
        fi
    done < "$BACKUP_FILE"
    echo ""

    if [[ "$DRY_RUN" == "true" ]]; then
        print_warning "DRY RUN - nothing was changed"
        exit 0
    fi

    read -p "Proceed with rollback? (y/n): " -n 1 -r
    echo ""
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        print_info "Aborted by user."
        exit 0
    fi

    local failed=0 manual=0
    while IFS='|' read -r img prev; do
        [[ -z "$img" ]] && continue
        if [[ "$prev" == "NONE" ]]; then
            if [[ -n "${QUAY_API_TOKEN:-}" && "$img" == quay.io/* ]]; then
                if curl -sf -X DELETE -H "Authorization: Bearer ${QUAY_API_TOKEN}" \
                    "https://quay.io/api/v1/repository/${img#quay.io/}/tag/${RELEASE_TAG}" </dev/null; then
                    print_success "Removed tag: ${img}:${RELEASE_TAG}"
                else
                    print_error "Failed to remove tag: ${img}:${RELEASE_TAG}"
                    failed=$((failed + 1))
                fi
            else
                # 'skopeo delete' removes by manifest digest and could also delete
                # the source tags that share it, so tags are removed via Quay API/UI.
                print_warning "Remove manually (Quay UI, or set QUAY_API_TOKEN): ${img}:${RELEASE_TAG}"
                manual=$((manual + 1))
            fi
        else
            if skopeo $SKOPEO_GLOBAL copy --all $SKOPEO_AUTH \
                "docker://${img}@${prev}" "docker://${img}:${RELEASE_TAG}" </dev/null; then
                print_success "Restored ${img}:${RELEASE_TAG} → ${prev}"
            else
                print_error "Failed to restore ${img}:${RELEASE_TAG} (manifest may have been garbage-collected; try the Quay UI tag history)"
                failed=$((failed + 1))
            fi
        fi
    done < "$BACKUP_FILE"

    echo ""
    if [[ $failed -gt 0 ]]; then
        print_error "$failed image(s) failed to roll back. Backup kept at $BACKUP_FILE"
        exit 1
    fi
    if [[ $manual -gt 0 ]]; then
        print_warning "$manual tag(s) need manual removal. Backup kept at $BACKUP_FILE"
        exit 0
    fi
    # Keep the backup so the rollback itself can be undone (re-run tag_images.sh
    # to re-create the release tags from the pinned digests in rdr/).
    mv -f "$BACKUP_FILE" "${BACKUP_FILE}.rolled-back"
    print_success "Rollback complete"
    print_info "Previous backup kept as ${BACKUP_FILE}.rolled-back"
    print_info "To redo the release tags, run: ./tag_images.sh -t $RELEASE_TAG"
    exit 0
}

if [[ "$ROLLBACK" == "true" ]]; then
    run_rollback
fi

print_info "RDR Container Image Tagging Script"
print_info "Release Tag: $RELEASE_TAG"
print_info "Method: $METHOD"
if [[ -n "$AUTHFILE" ]]; then
    print_info "Auth File: $AUTHFILE"
fi
echo ""

# Check if rdr/ directory exists
if [[ ! -d "rdr" ]]; then
    print_error "rdr/ directory not found! Please run this script from the repository root."
    exit 1
fi

# Auto-detect all images from rdr/ directory
print_info "Scanning rdr/ directory for container images..."

# Use parallel arrays for bash 3.x compatibility
declare -a image_names
declare -a image_source_refs   # immutable source ref per image: "@sha256:..." (or ":tag" fallback)

# Temporary file to collect all images with their current tags
temp_file=$(mktemp)
trap 'rm -f "$temp_file"' EXIT

# Pattern 1: pinned images from kustomize images: blocks (name + digest).
# The digest is the source of truth — copy THAT to :release-X, not the moving :latest tag.
find rdr -name kustomization.yaml -print0 2>/dev/null | while IFS= read -r -d '' kfile; do
    yq eval '.images[]? | .name + "|@" + .digest' "$kfile" 2>/dev/null
done | \
    grep -v "^$" | \
    grep -v "quay.io/prometheus" | \
    sort -u | \
while IFS='|' read -r image srcref; do
    if [[ -n "$image" ]] && ! grep -q "^${image}|" "$temp_file" 2>/dev/null; then
        echo "${image}|${srcref}" >> "$temp_file"
    fi
done

# Pattern 2: VM containerDisk images (url: docker://) — now digest-pinned too.
grep -rh "url:.*docker://" rdr/ --include="*.yaml" --include="*.yml" 2>/dev/null | \
    sort -u | \
while IFS= read -r line; do
    if [[ -n "$line" ]]; then
        # Strip to the bare ref: quay.io/ocsci/cirros-dd@sha256:... or name:tag
        full_image=$(echo "$line" | sed 's/.*docker:\/\///g' | sed 's/[[:space:]]*#.*//g' | sed "s/'//g" | sed 's/"//g')
        case "$full_image" in
            *@sha256:*)
                image="${full_image%@*}"
                srcref="@${full_image#*@}"
                ;;
            *)
                image="${full_image%:*}"
                srcref=":${full_image##*:}"
                ;;
        esac

        # Check if image already exists in temp file
        if ! grep -q "^${image}|" "$temp_file" 2>/dev/null; then
            echo "${image}|${srcref}" >> "$temp_file"
        fi
    fi
done

# Guard: fail if one image name is pinned to different digests anywhere in rdr/
dupes=$(cut -d'|' -f1 "$temp_file" | sort | uniq -d)
if [[ -n "$dupes" ]]; then
    print_error "Same image name pinned to different sources across rdr/:"
    echo "$dupes"
    exit 1
fi

# Read unique images into parallel arrays (avoid subshell by using process substitution correctly)
while IFS='|' read -r img_name img_src; do
    image_names+=("$img_name")
    image_source_refs+=("$img_src")
done < <(sort -u "$temp_file" 2>/dev/null)

total_images=${#image_names[@]}

if [[ $total_images -eq 0 ]]; then
    print_warning "No container images found in rdr/ directory"
    print_info "This might mean:"
    echo "  - All images are already tagged with a specific version"
    echo "  - There are no YAML files with container images"
    echo "  - You're not in the repository root directory"
    exit 0
fi

print_success "Found $total_images unique image(s) to tag"
echo ""

# Show the images that will be tagged
print_info "Images to be tagged:"
for ((i=0; i<${#image_names[@]}; i++)); do
    echo "  - ${image_names[$i]}${image_source_refs[$i]} → ${image_names[$i]}:${RELEASE_TAG}"
done
echo ""

# Precheck: run read-only checks. On its own it exits with the check result; combined
# with --dry-run it reports the checks and then falls through to the dry-run preview.
if [[ "$PRECHECK_ONLY" == "true" ]]; then
    run_precheck
    precheck_rc=$?
    if [[ "$DRY_RUN" != "true" ]]; then
        [[ $precheck_rc -ne 0 ]] && print_error "Precheck found blocking issues (see above)."
        exit $precheck_rc
    fi
    echo ""
    print_info "Continuing to dry-run preview (--precheck --dry-run)..."
    echo ""
fi

# Automatic precheck gate before a real run (opt out with --no-precheck).
if [[ "$DRY_RUN" != "true" && "$NO_PRECHECK" != "true" ]]; then
    if command -v skopeo &>/dev/null; then
        if ! run_precheck; then
            print_error "Aborting: precheck failed. Fix the issues above, pass --force to overwrite"
            print_info "conflicting tags, or re-run with --no-precheck to skip this gate."
            exit 1
        fi
        echo ""
    else
        print_warning "skopeo not found: skipping precheck gate"
    fi
fi

if [[ "$DRY_RUN" == "true" ]]; then
    print_warning "DRY RUN MODE - No images will be tagged or pushed"
    echo ""
fi

# Process each image
success_count=0
failed_count=0
skipped_count=0
declare -a failed_images
declare -a tagged_report
declare -a not_tagged_report
declare -a skipped_report

for ((i=0; i<${#image_names[@]}; i++)); do
    image="${image_names[$i]}"
    src_ref="${image_source_refs[$i]}"
    print_info "Processing: $image"

    if [[ "$DRY_RUN" == "true" ]]; then
        # Preview overwrite protection when we can inspect the live tag.
        dry_digest=""
        if command -v skopeo &>/dev/null; then
            dry_digest=$(get_current_tag_digest "$image" 2>/dev/null) || dry_digest=""
        fi
        if [[ "$src_ref" == @sha256:* && -n "$dry_digest" && "$dry_digest" == "${src_ref#@}" ]]; then
            print_success "Would skip: ${image}:${RELEASE_TAG} already at ${dry_digest}"
            skipped_count=$((skipped_count + 1))
            skipped_report+=("${image}${src_ref}|${image}:${RELEASE_TAG}|SKIPPED")
        elif [[ -n "$dry_digest" && "$dry_digest" != "NONE" && "$FORCE" != "true" ]]; then
            print_error "Would refuse: ${image}:${RELEASE_TAG} exists (${dry_digest}); needs --force"
            failed_count=$((failed_count + 1))
            not_tagged_report+=("${image}${src_ref}|${image}:${RELEASE_TAG}|SKIPPED-EXISTS")
        else
            echo "  Would tag: ${image}${src_ref} → ${image}:${RELEASE_TAG}"
            echo "  Would push: ${image}:${RELEASE_TAG}"
            success_count=$((success_count + 1))
            tagged_report+=("${image}${src_ref}|${image}:${RELEASE_TAG}|DRY-RUN")
        fi
    else
        if ! command -v skopeo &>/dev/null; then
            [[ -z "${warned_no_backup:-}" ]] && print_warning "skopeo not found: existing-tag protection and rollback backup are UNAVAILABLE; the tag will be overwritten blindly"
            warned_no_backup=1
        else
            # Inspect the live tag once; use it for overwrite protection and backup.
            if ! current_digest=$(get_current_tag_digest "$image"); then
                print_error "Skipping ${image}: could not read current ${RELEASE_TAG} state"
                failed_images+=("$image")
                failed_count=$((failed_count + 1))
                not_tagged_report+=("${image}${src_ref}|${image}:${RELEASE_TAG}|FAILED")
                echo ""
                continue
            fi

            # Idempotent skip: the tag already points at the exact source digest.
            if [[ "$src_ref" == @sha256:* && "$current_digest" == "${src_ref#@}" ]]; then
                print_success "Skipped: ${image}:${RELEASE_TAG} already at ${current_digest}"
                skipped_count=$((skipped_count + 1))
                skipped_report+=("${image}${src_ref}|${image}:${RELEASE_TAG}|SKIPPED")
                echo ""
                continue
            fi

            # Overwrite protection: the tag exists but points elsewhere.
            if [[ "$current_digest" != "NONE" && "$FORCE" != "true" ]]; then
                print_error "Refusing to overwrite ${image}:${RELEASE_TAG} (currently ${current_digest}, source ${src_ref#@}). Re-run with --force to overwrite."
                failed_images+=("$image")
                failed_count=$((failed_count + 1))
                not_tagged_report+=("${image}${src_ref}|${image}:${RELEASE_TAG}|SKIPPED-EXISTS")
                echo ""
                continue
            fi

            # Record state for rollback before overwriting.
            if ! record_previous_tag "$image" "$current_digest"; then
                print_error "Skipping ${image}: could not back up current ${RELEASE_TAG} state"
                failed_images+=("$image")
                failed_count=$((failed_count + 1))
                not_tagged_report+=("${image}${src_ref}|${image}:${RELEASE_TAG}|FAILED")
                echo ""
                continue
            fi
        fi
        case "$METHOD" in
            skopeo)
                # Use --all flag to explicitly preserve multi-arch manifests
                # This ensures all architectures (amd64, arm64, etc.) are copied

                # Build skopeo command with optional flags
                skopeo_opts="--all"
                if [[ -n "$AUTHFILE" ]]; then
                    skopeo_opts="$skopeo_opts --authfile $AUTHFILE"
                fi
                if [[ "$INSECURE_POLICY" == "true" ]]; then
                    skopeo_opts="$skopeo_opts --insecure-policy"
                fi

                if skopeo copy $skopeo_opts \
                    docker://${image}${src_ref} \
                    docker://${image}:${RELEASE_TAG} 2>&1; then
                    print_success "Tagged and pushed: ${image}:${RELEASE_TAG}"
                    success_count=$((success_count + 1))
                    tagged_report+=("${image}${src_ref}|${image}:${RELEASE_TAG}|TAGGED")
                else
                    print_error "Failed to tag: ${image}"
                    failed_images+=("$image")
                    failed_count=$((failed_count + 1))
                    not_tagged_report+=("${image}${src_ref}|${image}:${RELEASE_TAG}|FAILED")
                fi
                ;;
            docker|podman)
                # Pull, tag, and push
                # Note: docker/podman preserve multi-arch manifests by default when pulling
                # The manifest list is maintained across tag and push operations
                if ${METHOD} pull ${image}${src_ref} && \
                   ${METHOD} tag ${image}${src_ref} ${image}:${RELEASE_TAG} && \
                   ${METHOD} push ${image}:${RELEASE_TAG}; then
                    print_success "Tagged and pushed: ${image}:${RELEASE_TAG}"
                    success_count=$((success_count + 1))
                    tagged_report+=("${image}${src_ref}|${image}:${RELEASE_TAG}|TAGGED")
                else
                    print_error "Failed to tag: ${image}"
                    failed_images+=("$image")
                    failed_count=$((failed_count + 1))
                    not_tagged_report+=("${image}${src_ref}|${image}:${RELEASE_TAG}|FAILED")
                fi
                ;;
        esac
    fi
    echo ""
done

# Print summary
echo ""
echo "=========================================="
print_info "Release Tagging Report"
echo "=========================================="
echo ""
printf "  %-55s %-15s %s\n" "SOURCE" "TARGET TAG" "STATUS"
printf "  %-55s %-15s %s\n" "------" "----------" "------"

if [[ ${#tagged_report[@]} -gt 0 ]]; then
    for entry in "${tagged_report[@]}"; do
        IFS='|' read -r src dst status <<< "$entry"
        target_tag=$(echo "$dst" | sed 's/.*://')
        printf "  ${GREEN}%-55s %-15s %s${NC}\n" "$src" ":$target_tag" "$status"
    done
fi

if [[ ${#skipped_report[@]} -gt 0 ]]; then
    for entry in "${skipped_report[@]}"; do
        IFS='|' read -r src dst status <<< "$entry"
        target_tag=$(echo "$dst" | sed 's/.*://')
        printf "  ${YELLOW}%-55s %-15s %s${NC}\n" "$src" ":$target_tag" "$status"
    done
fi

if [[ ${#not_tagged_report[@]} -gt 0 ]]; then
    for entry in "${not_tagged_report[@]}"; do
        IFS='|' read -r src dst status <<< "$entry"
        target_tag=$(echo "$dst" | sed 's/.*://')
        printf "  ${RED}%-55s %-15s %s${NC}\n" "$src" ":$target_tag" "$status"
    done
fi

echo ""
echo "  Total: $total_images | Tagged: $success_count | Skipped: $skipped_count | Failed: $failed_count"
echo ""

if [[ $failed_count -gt 0 ]]; then
    refused=0
    for entry in "${not_tagged_report[@]}"; do
        [[ "$entry" == *"|SKIPPED-EXISTS" ]] && refused=$((refused + 1))
    done
    if [[ ${#failed_images[@]} -gt 0 ]]; then
        print_error "Failed to tag the following images:"
        for failed_image in "${failed_images[@]}"; do
            echo "  - $failed_image"
        done
        echo ""
    fi
    if [[ $refused -gt 0 ]]; then
        print_warning "$refused tag(s) already exist with a different digest and were NOT overwritten."
        print_info "Re-run with --force to overwrite them: ./tag_images.sh -t $RELEASE_TAG --force"
        echo ""
    fi
    exit 1
fi

if [[ "$DRY_RUN" == "true" ]]; then
    print_success "Dry run completed successfully!"
    print_info "Run without -d flag to actually tag and push images"
else
    print_success "All images tagged and pushed successfully!"
    echo ""
    print_info "Next steps:"
    echo "  1. Verify images: ./verify_images.sh -t $RELEASE_TAG"
    echo "  2. Create release: ./create_rdr_release.sh -b $RELEASE_TAG"
    echo ""
    print_info "To undo: ./tag_images.sh -t $RELEASE_TAG --rollback"
fi

echo ""
