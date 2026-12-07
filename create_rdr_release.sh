#!/bin/bash

# Script to create a release branch and update RDR workload images
# This script only affects the rdr/ folder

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

Create a release branch and update RDR workload image tags.

OPTIONS:
    -b, --branch BRANCH_NAME    Release branch name (required)
    -p, --push                  Push changes to remote repository
    -f, --force                Reuse an existing LOCAL branch and allow pushing to an
                               existing REMOTE branch. Without this, the script refuses
                               to touch a branch that already exists (local or remote).
    -d, --dry-run              Show what would be changed without making changes
    -c, --check                Run preflight checks only (verify prerequisites)
    -r, --rollback             Undo a release: delete the local release branch and,
                               after confirmation, the remote one (use with -d to preview)
    --cherry-pick COMMITS      Backport commit(s) onto an EXISTING release branch, then
                               re-normalize rdr/ image tags & branch refs to :BRANCH_NAME.
                               Accepts a comma-separated list and/or a range (a..b).
                               Requires -b. Never creates or re-cuts the branch.
                               Combine with -d to preview and -p to push.
                               Combine with -r/--rollback to UNDO only that backport
                               (git revert of its commits; nothing else on the branch).
    -h, --help                 Show this help message

EXAMPLES:
    $0 -b release-4.17
    $0 --branch release-4.17 --push
    $0 -b release-4.17 -d
    $0 -b release-4.17 -c
    $0 -b release-4.17 --force
    $0 -b release-4.17 --rollback
    $0 -b release-4.17 --rollback -d
    $0 -b release-4.17 --cherry-pick abc1234 -d
    $0 -b release-4.17 --cherry-pick abc1234,def5678 -p
    $0 -b release-4.17 --cherry-pick abc1234..def5678 -p
    $0 -b release-4.17 --cherry-pick abc1234 --rollback -d
    $0 -b release-4.17 --cherry-pick abc1234 --rollback -p

DESCRIPTION:
    This script will:
    1. Create a new git branch with the specified name
    2. Update all image tags in rdr/ folder from ':latest' to ':BRANCH_NAME'
       (excluding external images like quay.io/prometheus/*)
    3. Commit the changes
    4. Optionally push to remote

EOF
    exit 1
}

# Parse command line arguments
BRANCH_NAME=""
PUSH_TO_REMOTE=false
DRY_RUN=false
PREFLIGHT=false
ROLLBACK=false
FORCE=false
CHERRY_PICK=""

while [[ $# -gt 0 ]]; do
    case $1 in
        -b|--branch)
            BRANCH_NAME="$2"
            shift 2
            ;;
        --cherry-pick)
            CHERRY_PICK="$2"
            shift 2
            ;;
        -p|--push)
            PUSH_TO_REMOTE=true
            shift
            ;;
        -d|--dry-run)
            DRY_RUN=true
            shift
            ;;
        -c|--check)
            PREFLIGHT=true
            shift
            ;;
        -f|--force)
            FORCE=true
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

# Validate branch name
if [[ -z "$BRANCH_NAME" ]]; then
    print_error "Branch name is required!"
    usage
fi

# Prevent using reserved names
if [[ "$BRANCH_NAME" == "master" || "$BRANCH_NAME" == "main" ]]; then
    print_error "Cannot use 'master' or 'main' as release branch name!"
    print_info "These are reserved for the main development branches."
    print_info "Use a release branch name like: release-4.17, release-4.18, etc."
    exit 1
fi

if [[ "$BRANCH_NAME" == "latest" ]]; then
    print_error "Cannot use 'latest' as release branch name!"
    print_info "'latest' is the tag being replaced, not a valid release name."
    print_info "Use a semantic release name like: release-4.17, release-4.18, etc."
    exit 1
fi

# Enforce that branch name must start with "release-"
if [[ ! "$BRANCH_NAME" =~ ^release- ]]; then
    print_error "Branch name must start with 'release-'"
    print_info "Current value: $BRANCH_NAME"
    print_info "Valid examples: release-4.17, release-4.18, release-5.0, etc."
    exit 1
fi

# Cherry-pick modes:
#   --cherry-pick <shas>              → backport commit(s) onto the release branch
#   --cherry-pick <shas> --rollback   → undo ONLY that backport (git revert, see below)
# It cannot be combined with --check (preflight is for fresh-branch creation).
if [[ -n "$CHERRY_PICK" && "$PREFLIGHT" == "true" ]]; then
    print_error "--cherry-pick cannot be combined with --check."
    exit 1
fi

# Check if we're in a git repository
if ! git rev-parse --git-dir > /dev/null 2>&1; then
    print_error "Not in a git repository!"
    exit 1
fi

# Check if rdr/ directory exists
if [[ ! -d "rdr" ]]; then
    print_error "rdr/ directory not found! Please run this script from the repository root."
    exit 1
fi

# Fail fast: refuse to touch a branch that already exists (local or remote) unless
# --force. Skipped for rollback (which needs the branch) and preflight (read-only).
# This runs before any side effects, including in dry-run, so the preview is honest.
if [[ "$ROLLBACK" != "true" && "$PREFLIGHT" != "true" && -z "$CHERRY_PICK" ]]; then
    branch_exists_local=false
    branch_exists_remote=false
    git rev-parse --verify "$BRANCH_NAME" >/dev/null 2>&1 && branch_exists_local=true
    git ls-remote --exit-code --heads origin "$BRANCH_NAME" >/dev/null 2>&1 && branch_exists_remote=true

    if [[ "$branch_exists_local" == "true" || "$branch_exists_remote" == "true" ]]; then
        where=""
        [[ "$branch_exists_local" == "true" ]] && where="local"
        [[ "$branch_exists_remote" == "true" ]] && where="${where:+$where and }remote (origin)"
        if [[ "$FORCE" != "true" ]]; then
            print_error "Branch '$BRANCH_NAME' already exists ($where)."
            print_info "Refusing to overwrite an existing release branch."
            print_info "Re-run with --force to reuse it, or pick a new branch name."
            remove_hint="git branch -D $BRANCH_NAME"
            [[ "$branch_exists_remote" == "true" ]] && remove_hint="$remove_hint && git push origin --delete $BRANCH_NAME"
            print_info "To remove it first: $remove_hint"
            exit 1
        fi
        print_warning "Branch '$BRANCH_NAME' already exists ($where); proceeding because --force was given (no force-push)."
    fi
fi

# Undo a release: delete the release branch (local and, if confirmed, remote).
# 'master'/'main' is never modified by the release script, so deleting the
# branch fully restores the pre-release state of the repository.
run_rollback() {
    local branch=$1
    local dry_run=$2
    local base=""
    local b
    for b in master main; do
        if git rev-parse --verify "$b" &>/dev/null; then
            base="$b"
            break
        fi
    done

    local local_exists=0 remote_exists=0
    local local_sha="" remote_sha=""
    if git rev-parse --verify "$branch" &>/dev/null; then
        local_exists=1
        local_sha=$(git rev-parse "$branch")
    fi
    local remote_heads
    if remote_heads=$(git ls-remote --heads origin "$branch" 2>/dev/null); then
        if echo "$remote_heads" | grep -q "refs/heads/${branch}$"; then
            remote_exists=1
            remote_sha=$(echo "$remote_heads" | grep "refs/heads/${branch}$" | awk '{print $1}' | head -1)
        fi
    else
        print_warning "Cannot reach remote 'origin'; remote branch state is unknown."
    fi

    if [[ "$local_exists" -eq 0 && "$remote_exists" -eq 0 ]]; then
        print_info "Branch '$branch' does not exist locally or on remote. Nothing to roll back."
        return 0
    fi

    print_info "Rollback plan for '$branch':"
    [[ "$local_exists" -eq 1 ]] && echo "  - Delete local branch '$branch' (switching to '${base:-?}' first if needed)"
    [[ "$remote_exists" -eq 1 ]] && echo "  - Delete remote branch 'origin/$branch' (asks separately)"
    echo ""

    if [[ "$dry_run" == "true" ]]; then
        print_warning "DRY RUN - nothing was changed"
        return 0
    fi

    read -p "Proceed with rollback? (y/n): " -n 1 -r
    echo ""
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        print_info "Aborted by user."
        return 0
    fi

    local deleted_local=0 deleted_remote=0
    if [[ "$local_exists" -eq 1 ]]; then
        if [[ "$(git rev-parse --abbrev-ref HEAD)" == "$branch" ]]; then
            if [[ -z "$base" ]]; then
                print_error "Cannot find 'master' or 'main' to switch to. Check out another branch and retry."
                return 1
            fi
            if [[ -n $(git status -s) ]]; then
                print_warning "Uncommitted changes on '$branch' will be discarded:"
                git status -s
                read -p "Discard them and continue? (y/n): " -n 1 -r
                echo ""
                if [[ ! $REPLY =~ ^[Yy]$ ]]; then
                    print_info "Aborted by user."
                    return 0
                fi
                git checkout -f "$base"
            else
                git checkout "$base"
            fi
        fi
        git branch -D "$branch"
        deleted_local=1
        print_success "Deleted local branch: $branch"
    fi

    if [[ "$remote_exists" -eq 1 ]]; then
        print_warning "Deleting the remote branch breaks any ArgoCD ApplicationSet or ACM"
        print_warning "Subscription that already points at '$branch' (targetRevision / git-branch)."
        read -p "Delete remote branch 'origin/$branch'? (y/n): " -n 1 -r
        echo ""
        if [[ $REPLY =~ ^[Yy]$ ]]; then
            git push origin --delete "$branch"
            deleted_remote=1
            print_success "Deleted remote branch: origin/$branch"
        else
            print_info "Remote branch kept."
        fi
    fi

    # Save the commands to undo this rollback (the SHAs are otherwise easy to lose).
    local undo_file=".release-backups/${branch}.branch"
    local undo_cmds=""
    if [[ "$deleted_local" -eq 1 ]]; then
        undo_cmds+="git branch ${branch} ${local_sha}"$'\n'
    fi
    if [[ "$deleted_remote" -eq 1 ]]; then
        # Needs the commit object locally; if it is not, fetch it first (e.g. git fetch origin <sha>).
        undo_cmds+="git push origin ${remote_sha}:refs/heads/${branch}"$'\n'
    fi
    if [[ -n "$undo_cmds" ]]; then
        mkdir -p .release-backups
        printf '# Undo of: create_rdr_release.sh -b %s --rollback\n%s' "$branch" "$undo_cmds" > "$undo_file"
        echo ""
        print_info "To undo this rollback, run:"
        printf '%s' "$undo_cmds" | sed 's/^/  /'
        print_info "(saved to $undo_file; or re-run: $0 -b $branch --push, if master is unchanged)"
    fi

    echo ""
    print_info "Container image tags are NOT affected by this command."
    print_info "To undo those, run: ./tag_images.sh -t $branch --rollback"
}

# Whole-branch rollback (delete the branch). Skipped when --cherry-pick is also set:
# that combination is the TARGETED backport rollback, handled later via git revert.
if [[ "$ROLLBACK" == "true" && -z "$CHERRY_PICK" ]]; then
    run_rollback "$BRANCH_NAME" "$DRY_RUN"
    exit $?
fi

print_info "Starting RDR release process for branch: $BRANCH_NAME"
echo ""

# Check quay.io login
check_quay_login() {
    local container_cli=""
    if command -v podman &>/dev/null; then
        container_cli="podman"
    elif command -v docker &>/dev/null; then
        container_cli="docker"
    else
        print_warning "Neither podman nor docker found. Cannot verify quay.io login."
        read -p "Do you want to continue anyway? (y/n): " -n 1 -r
        echo ""
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            print_info "Aborted by user."
            exit 0
        fi
        return
    fi

    print_info "Checking quay.io login using $container_cli..."
    if $container_cli login --get-login quay.io &>/dev/null; then
        local user
        user=$($container_cli login --get-login quay.io 2>/dev/null)
        print_success "Logged into quay.io as: $user"
    else
        print_warning "Not logged into quay.io via $container_cli."
        print_info "Run '$container_cli login quay.io' to authenticate."
        read -p "Do you want to continue anyway? (y/n): " -n 1 -r
        echo ""
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            print_info "Aborted by user."
            exit 0
        fi
    fi
}

run_preflight() {
    local branch=$1
    local pass=0 fail=0 warn=0

    echo ""
    print_info "=== Preflight Checks ==="
    echo ""

    # 1. Required CLI tools
    local missing_tools=()
    for tool in git sed find grep; do
        if ! command -v "$tool" &>/dev/null; then
            missing_tools+=("$tool")
        fi
    done
    if [[ ${#missing_tools[@]} -eq 0 ]]; then
        echo -e "  ${GREEN}[PASS]${NC} Required CLI tools (git, sed, find, grep)"
        pass=$((pass + 1))
    else
        echo -e "  ${RED}[FAIL]${NC} Required CLI tools — missing: ${missing_tools[*]}"
        fail=$((fail + 1))
    fi

    # 2. Git repository
    if git rev-parse --git-dir &>/dev/null; then
        echo -e "  ${GREEN}[PASS]${NC} Inside a git repository"
        pass=$((pass + 1))
    else
        echo -e "  ${RED}[FAIL]${NC} Not inside a git repository"
        fail=$((fail + 1))
    fi

    # 3. rdr/ directory exists
    if [[ -d "rdr" ]]; then
        echo -e "  ${GREEN}[PASS]${NC} rdr/ directory exists"
        pass=$((pass + 1))
    else
        echo -e "  ${RED}[FAIL]${NC} rdr/ directory not found (run from repo root)"
        fail=$((fail + 1))
    fi

    # 4. On master/main branch
    local current_branch
    current_branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null)
    if [[ "$current_branch" == "master" || "$current_branch" == "main" ]]; then
        echo -e "  ${GREEN}[PASS]${NC} On branch: $current_branch"
        pass=$((pass + 1))
    else
        echo -e "  ${YELLOW}[WARN]${NC} Not on master/main (current: $current_branch)"
        warn=$((warn + 1))
    fi

    # 5. Remote reachable
    if git ls-remote origin HEAD &>/dev/null; then
        echo -e "  ${GREEN}[PASS]${NC} Remote 'origin' is reachable"
        pass=$((pass + 1))
    else
        echo -e "  ${RED}[FAIL]${NC} Cannot reach remote 'origin'"
        fail=$((fail + 1))
    fi

    # 6. Branch doesn't already exist (local + remote)
    local branch_exists_local=0 branch_exists_remote=0
    if git rev-parse --verify "$branch" &>/dev/null; then
        branch_exists_local=1
    fi
    if git ls-remote --heads origin "$branch" 2>/dev/null | grep -q "$branch"; then
        branch_exists_remote=1
    fi
    if [[ "$branch_exists_local" -eq 0 && "$branch_exists_remote" -eq 0 ]]; then
        echo -e "  ${GREEN}[PASS]${NC} Branch '$branch' does not exist (local or remote)"
        pass=$((pass + 1))
    else
        local where=""
        [[ "$branch_exists_local" -eq 1 ]] && where="local"
        [[ "$branch_exists_remote" -eq 1 ]] && where="${where:+$where + }remote"
        echo -e "  ${RED}[FAIL]${NC} Branch '$branch' already exists ($where)"
        fail=$((fail + 1))
    fi

    # 7. Container CLI available
    local container_cli=""
    if command -v podman &>/dev/null; then
        container_cli="podman"
    elif command -v docker &>/dev/null; then
        container_cli="docker"
    fi
    if [[ -n "$container_cli" ]]; then
        echo -e "  ${GREEN}[PASS]${NC} Container CLI available: $container_cli"
        pass=$((pass + 1))
    else
        echo -e "  ${YELLOW}[WARN]${NC} No container CLI (podman/docker) found — skipping login check"
        warn=$((warn + 1))
    fi

    # 8. quay.io login
    if [[ -n "$container_cli" ]]; then
        if $container_cli login --get-login quay.io &>/dev/null; then
            local user
            user=$($container_cli login --get-login quay.io 2>/dev/null)
            echo -e "  ${GREEN}[PASS]${NC} Logged into quay.io as: $user"
            pass=$((pass + 1))
        else
            echo -e "  ${RED}[FAIL]${NC} Not logged into quay.io (run: $container_cli login quay.io)"
            fail=$((fail + 1))
        fi
    else
        echo -e "  ${YELLOW}[WARN]${NC} quay.io login — skipped (no container CLI)"
        warn=$((warn + 1))
    fi

    # 9. skopeo available
    local has_skopeo=0
    if command -v skopeo &>/dev/null; then
        echo -e "  ${GREEN}[PASS]${NC} skopeo is available"
        pass=$((pass + 1))
        has_skopeo=1
    else
        echo -e "  ${YELLOW}[WARN]${NC} skopeo not found"
        warn=$((warn + 1))
    fi

    # 10. Verify source images exist on quay.io
    if [[ "$has_skopeo" -eq 1 ]]; then
        echo ""
        print_info "Verifying source images exist on quay.io..."
        local all_images
        all_images=$(
            {
                grep -rh "image:.*:latest" rdr/ --include="*.yaml" --include="*.yml" 2>/dev/null
                grep -rh "value:.*:latest" rdr/ --include="*.yaml" --include="*.yml" 2>/dev/null
            } | grep -v "quay.io/prometheus" | grep -v "^\s*#" \
              | sed -E "s/.*(image|value):[[:space:]]*//" \
              | sed "s/['\"]//g" \
              | sort -u
        )
        local vm_imgs
        vm_imgs=$(
            grep -rh "url:.*docker://" rdr/ --include="*.yaml" --include="*.yml" 2>/dev/null \
              | grep -v "^\s*#" \
              | sed -E "s/.*url:[[:space:]]*//" \
              | sed "s/['\"]//g" | sed "s|docker://||" \
              | sort -u
        )
        local combined
        combined=$(echo -e "${all_images}\n${vm_imgs}" | grep -v "^$" | sort -u)

        if [[ -n "$combined" ]]; then
            local img_pass=0 img_fail=0
            while IFS= read -r img; do
                if skopeo inspect "docker://${img}" &>/dev/null; then
                    echo -e "  ${GREEN}[PASS]${NC} Image exists: $img"
                    img_pass=$((img_pass + 1))
                else
                    echo -e "  ${RED}[FAIL]${NC} Image NOT found: $img"
                    img_fail=$((img_fail + 1))
                fi
            done <<< "$combined"
            pass=$((pass + img_pass))
            fail=$((fail + img_fail))
        else
            echo -e "  ${YELLOW}[WARN]${NC} No images found in rdr/ YAML files"
            warn=$((warn + 1))
        fi
    else
        echo -e "  ${YELLOW}[WARN]${NC} Image existence check — skipped (skopeo not found)"
        warn=$((warn + 1))
    fi

    # Summary
    echo ""
    print_info "=== Preflight Summary ==="
    echo -e "  ${GREEN}PASS: $pass${NC}  ${RED}FAIL: $fail${NC}  ${YELLOW}WARN: $warn${NC}"
    echo ""

    if [[ "$fail" -gt 0 ]]; then
        print_error "Preflight checks failed. Fix the issues above before running the release."
        return 1
    else
        print_success "All preflight checks passed!"
        return 0
    fi
}

# Run preflight checks if requested
if [[ "$PREFLIGHT" == "true" ]]; then
    run_preflight "$BRANCH_NAME"
    exit $?
fi

if [[ "$DRY_RUN" == "false" && -z "$CHERRY_PICK" ]]; then
    check_quay_login
    echo ""
fi

# Check for uncommitted changes (cherry-pick enforces a clean tree in its own handler)
if [[ -z "$CHERRY_PICK" && -n $(git status -s) ]]; then
    print_warning "You have uncommitted changes:"
    git status -s
    echo ""
    read -p "Do you want to continue? (y/n): " -n 1 -r
    echo ""
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        print_info "Aborted by user."
        exit 0
    fi
fi

# Function to update image tags and branch references in a file
update_file() {
    local file=$1
    local branch=$2
    local dry_run=$3

    # Check for image tags (excluding prometheus images)
    local has_image_tags=0
    if grep "image:.*:latest" "$file" 2>/dev/null | grep -qv "quay.io/prometheus"; then
        has_image_tags=1
    fi

    # Check for kustomize patch value: image references (excluding prometheus)
    local has_kustomize_images=0
    if grep "value:.*:latest" "$file" 2>/dev/null | grep -qv "quay.io/prometheus"; then
        has_kustomize_images=1
    fi

    # Check for kustomize images: transformer metadata (newTag: latest).
    # The digest still wins at render time; this just keeps the tag metadata truthful.
    local has_newtag=0
    if grep -q "newTag: latest" "$file" 2>/dev/null; then
        has_newtag=1
    fi

    # Check for targetRevision: master
    local has_target_revision=0
    if grep -q "targetRevision: master" "$file" 2>/dev/null; then
        has_target_revision=1
    fi

    # Check for git-branch: master or github-branch: master, or a BuildConfig
    # git source "ref: master" (data-viewer builds its source from this repo)
    local has_git_branch=0
    if grep -q -E "git-branch: master|github-branch: master|^[[:space:]]*ref: master$" "$file" 2>/dev/null; then
        has_git_branch=1
    fi

    # Check for GitHub raw URLs with master branch
    local has_github_url=0
    if grep -q "raw.githubusercontent.com/red-hat-storage/ocs-workloads/master" "$file" 2>/dev/null; then
        has_github_url=1
    fi

    # Check for VM containerDisk images (url: docker://)
    local has_vm_images=0
    if grep -q "url:.*docker://" "$file" 2>/dev/null; then
        has_vm_images=1
    fi

    # Warn about non-master branch references in git-branch/github-branch annotations
    if grep -q -E "git-branch:|github-branch:" "$file" 2>/dev/null; then
        local non_master_branches
        non_master_branches=$(grep -E "git-branch:|github-branch:" "$file" | grep -v "master" | grep -v "^\s*#")
        if [[ -n "$non_master_branches" ]]; then
            print_warning "Skipping non-master branch reference in $file:"
            echo "$non_master_branches" | while read -r line; do
                echo "    $line"
            done
        fi
    fi

    # Skip if no changes needed
    if [[ "$has_image_tags" -eq 0 && "$has_kustomize_images" -eq 0 && "$has_newtag" -eq 0 && "$has_target_revision" -eq 0 && "$has_git_branch" -eq 0 && "$has_github_url" -eq 0 && "$has_vm_images" -eq 0 ]]; then
        return 1
    fi

    print_info "Updating: $file"

    if [[ "$dry_run" == "true" ]]; then
        print_warning "DRY RUN - Would update:"

        # Show image tag changes (excluding prometheus images)
        if [[ "$has_image_tags" -eq 1 ]]; then
            echo "  Image tags:"
            grep "image:.*:latest" "$file" | grep -v "quay.io/prometheus" | sed "s/image:/  /" | while read -r line; do
                echo "    OLD: $line"
                echo "    NEW: ${line/:latest/:${branch}}"
            done
        fi

        # Show targetRevision changes
        if [[ "$has_target_revision" -eq 1 ]]; then
            echo "  Target Revision:"
            grep "targetRevision: master" "$file" | while read -r line; do
                echo "    OLD: $line"
                echo "    NEW: ${line/master/${branch}}"
            done
        fi

        # Show git-branch changes
        if [[ "$has_git_branch" -eq 1 ]]; then
            echo "  Git Branch:"
            grep -E "git-branch: master|github-branch: master|^[[:space:]]*ref: master$" "$file" | while read -r line; do
                echo "    OLD: $line"
                echo "    NEW: ${line/master/${branch}}"
            done
        fi

        # Show GitHub URL changes
        if [[ "$has_github_url" -eq 1 ]]; then
            echo "  GitHub URLs:"
            grep "raw.githubusercontent.com/red-hat-storage/ocs-workloads/master" "$file" | while read -r line; do
                echo "    OLD: ...ocs-workloads/master/..."
                echo "    NEW: ...ocs-workloads/${branch}/..."
            done
        fi

        # Show kustomize patch value: image changes (excluding prometheus)
        if [[ "$has_kustomize_images" -eq 1 ]]; then
            echo "  Kustomize patch images:"
            grep "value:.*:latest" "$file" | grep -v "quay.io/prometheus" | while read -r line; do
                echo "    OLD: $line"
                echo "    NEW: ${line/:latest/:${branch}}"
            done
        fi

        # Show kustomize images: newTag metadata changes
        if [[ "$has_newtag" -eq 1 ]]; then
            echo "  Kustomize images: newTag (digest unchanged):"
            grep "newTag: latest" "$file" | while read -r line; do
                echo "    OLD: $line"
                echo "    NEW: ${line/newTag: latest/newTag: ${branch}}"
            done
        fi

        # Show VM containerDisk image changes (excluding prometheus)
        if [[ "$has_vm_images" -eq 1 ]]; then
            echo "  VM Images (containerDisk):"
            grep "url:.*docker://" "$file" | while read -r line; do
                local old_url=$(echo "$line" | sed 's/.*url:[[:space:]]*//g' | sed "s/'//g" | sed 's/"//g')
                local new_url=$(echo "$old_url" | sed "s/\(.*\):[^:]*$/\1:${branch}/")
                echo "    OLD: $old_url"
                echo "    NEW: $new_url"
            done
        fi
    else
        # Apply changes based on OS
        if [[ "$OSTYPE" == "darwin"* ]]; then
            # macOS sed requires '' after -i
            [[ "$has_image_tags" -eq 1 ]] && sed -i '' "/quay.io\/prometheus/!s/:latest/:${branch}/g" "$file"
            [[ "$has_kustomize_images" -eq 1 ]] && sed -i '' "/quay.io\/prometheus/!s/:latest/:${branch}/g" "$file"
            [[ "$has_newtag" -eq 1 ]] && sed -i '' "s/newTag: latest/newTag: ${branch}/g" "$file"
            [[ "$has_target_revision" -eq 1 ]] && sed -i '' "s/targetRevision: master/targetRevision: ${branch}/g" "$file"
            [[ "$has_git_branch" -eq 1 ]] && sed -i '' "s/\(git-branch: \)master/\1${branch}/g; s/\(github-branch: \)master/\1${branch}/g; s/^\([[:space:]]*ref: \)master$/\1${branch}/" "$file"
            [[ "$has_github_url" -eq 1 ]] && sed -i '' "s|raw.githubusercontent.com/red-hat-storage/ocs-workloads/master|raw.githubusercontent.com/red-hat-storage/ocs-workloads/${branch}|g" "$file"
            # Do NOT rewrite digest-pinned VM URLs (@sha256:...) — the digest is immutable.
            [[ "$has_vm_images" -eq 1 ]] && sed -i '' "/@sha256:/!s|\(url:.*docker://[^:]*\):[^'\"[:space:]]*|\1:${branch}|g" "$file"
        else
            # Linux sed doesn't need '' after -i
            [[ "$has_image_tags" -eq 1 ]] && sed -i "/quay.io\/prometheus/!s/:latest/:${branch}/g" "$file"
            [[ "$has_kustomize_images" -eq 1 ]] && sed -i "/quay.io\/prometheus/!s/:latest/:${branch}/g" "$file"
            [[ "$has_newtag" -eq 1 ]] && sed -i "s/newTag: latest/newTag: ${branch}/g" "$file"
            [[ "$has_target_revision" -eq 1 ]] && sed -i "s/targetRevision: master/targetRevision: ${branch}/g" "$file"
            [[ "$has_git_branch" -eq 1 ]] && sed -i "s/\(git-branch: \)master/\1${branch}/g; s/\(github-branch: \)master/\1${branch}/g; s/^\([[:space:]]*ref: \)master$/\1${branch}/" "$file"
            [[ "$has_github_url" -eq 1 ]] && sed -i "s|raw.githubusercontent.com/red-hat-storage/ocs-workloads/master|raw.githubusercontent.com/red-hat-storage/ocs-workloads/${branch}|g" "$file"
            # Do NOT rewrite digest-pinned VM URLs (@sha256:...) — the digest is immutable.
            [[ "$has_vm_images" -eq 1 ]] && sed -i "/@sha256:/!s|\(url:.*docker://[^:]*\):[^'\"[:space:]]*|\1:${branch}|g" "$file"
        fi
        print_success "Updated: $file"
    fi
    return 0
}

# --- Cherry-pick helpers -----------------------------------------------------

# Expand a comma/space list that may contain ranges (a..b) into concrete commit
# SHAs, oldest-first, de-duplicated. Unresolvable tokens are silently dropped
# here; callers validate separately.
_expand_commits() {
    local raw=$1 t
    for t in $(echo "$raw" | tr ',' ' '); do
        if [[ "$t" == *..* ]]; then
            git rev-list --reverse "$t" 2>/dev/null
        else
            git rev-parse --verify --quiet "${t}^{commit}" 2>/dev/null
        fi
    done | awk 'NF && !seen[$0]++'
}

# Confirm the release branch exists somewhere; sets globals cp_local / cp_remote.
# Returns 1 (with guidance) if it exists nowhere — we never create it here.
_require_release_branch() {
    local branch=$1
    cp_local=false
    cp_remote=false
    git rev-parse --verify "$branch" >/dev/null 2>&1 && cp_local=true
    git ls-remote --exit-code --heads origin "$branch" >/dev/null 2>&1 && cp_remote=true
    if [[ "$cp_local" == "false" && "$cp_remote" == "false" ]]; then
        print_error "Release branch '$branch' does not exist (local or remote)."
        print_info "This operates on an EXISTING release branch; it never creates one."
        print_info "Create the release first with: $0 -b $branch -p"
        return 1
    fi
    return 0
}

# Check out the release branch and refuse to proceed on a stale/diverged base
# (prevents a wrong backport base and a later non-fast-forward push).
_checkout_release_branch() {
    local branch=$1
    if [[ "$cp_local" == "true" ]]; then
        git checkout "$branch" || return 1
    else
        print_info "Local branch missing; checking out from origin/$branch"
        git fetch origin "$branch" || { print_error "Failed to fetch origin/$branch"; return 1; }
        git checkout -b "$branch" --track "origin/$branch" || return 1
        return 0
    fi
    if [[ "$cp_remote" == "true" ]]; then
        if git fetch origin "$branch" >/dev/null 2>&1; then
            local behind ahead
            behind=$(git rev-list --count "${branch}..origin/${branch}" 2>/dev/null || echo 0)
            ahead=$(git rev-list --count "origin/${branch}..${branch}" 2>/dev/null || echo 0)
            if [[ "$behind" -gt 0 && "$ahead" -gt 0 ]]; then
                print_error "Local '$branch' has diverged from origin/$branch (ahead $ahead, behind $behind)."
                print_info "Reconcile first (e.g. git pull --rebase origin $branch), then retry."
                return 1
            elif [[ "$behind" -gt 0 ]]; then
                print_error "Local '$branch' is $behind commit(s) behind origin/$branch."
                print_info "Update first: git pull --ff-only origin $branch"
                return 1
            fi
        else
            print_warning "Could not fetch origin/$branch; proceeding with local state."
        fi
    fi
    return 0
}

# Given the ORIGINAL commit SHAs the user passed, find the commits ON the release
# branch that a backport created for them: the content commit (git cherry-pick -x
# stamps "cherry picked from commit <sha>") and its normalization commit (stamped
# with a "Backport-of: <sha>" trailer). Output is newest-first, de-duplicated.
_find_backport_targets() {
    local ref=$1 raw=$2
    local resolved; resolved=$(_expand_commits "$raw")
    local targets="" osha
    while IFS= read -r osha; do
        [[ -z "$osha" ]] && continue
        targets+=$(git log --format=%H --grep="cherry picked from commit $osha" "$ref" 2>/dev/null)$'\n'
        targets+=$(git log --format=%H --grep="Backport-of: $osha" "$ref" 2>/dev/null)$'\n'
    done <<< "$resolved"
    targets=$(printf '%s\n' "$targets" | awk 'NF && !seen[$0]++')
    [[ -z "$targets" ]] && return 0
    # Drop commits that already have a revert on this branch (git revert records
    # "This reverts commit <sha>."), so re-running a rollback is a clean no-op.
    local kept="" cand
    while IFS= read -r cand; do
        [[ -z "$cand" ]] && continue
        if git log --format=%H --grep="This reverts commit $cand" "$ref" 2>/dev/null | grep -q .; then
            continue
        fi
        kept+="$cand"$'\n'
    done <<< "$targets"
    kept=$(printf '%s\n' "$kept" | awk 'NF')
    [[ -z "$kept" ]] && return 0
    # Re-order to strict newest-first (topo) so reverts apply cleanly.
    git rev-list --topo-order "$ref" 2>/dev/null | grep -Fxf <(printf '%s\n' "$kept") || true
}

# Backport commit(s) onto an EXISTING release branch, then re-normalize rdr/ tags/refs.
# This never creates or re-cuts the branch, so it brings in ONLY the chosen commits
# (not everything merged to master since the branch was cut).
run_cherry_pick() {
    local branch=$1
    local commits=$2
    local dry_run=$3

    _require_release_branch "$branch" || return 1

    # Resolve to concrete SHAs (expands ranges); fail if nothing resolves.
    local resolved; resolved=$(_expand_commits "$commits")
    if [[ -z "$resolved" ]]; then
        print_error "No valid commit resolved from: $commits"
        return 1
    fi

    if [[ "$dry_run" == "true" ]]; then
        print_warning "DRY RUN - nothing will be changed"
        echo ""
        print_info "Would check out existing branch: $branch"
        print_info "Would cherry-pick the following onto '$branch' (already-present commits are skipped):"
        local s
        while IFS= read -r s; do
            git --no-pager show -s --format='    %h %s' "$s"
        done <<< "$resolved"
        echo ""
        print_info "Then the transform pass would normalize any ':latest' / 'master' references"
        print_info "introduced by those commits in rdr/ to ':$branch' (digests preserved)."
        [[ "$PUSH_TO_REMOTE" == "true" ]] && print_info "Then it would push '$branch' to origin."
        return 0
    fi

    _checkout_release_branch "$branch" || return 1

    # cherry-pick requires a clean working tree.
    if [[ -n $(git status -s) ]]; then
        print_error "Working tree is not clean. Commit or stash your changes first."
        git status -s
        return 1
    fi

    # Skip commits already present on the branch (avoids empty cherry-picks).
    local to_apply="" sha
    while IFS= read -r sha; do
        [[ -z "$sha" ]] && continue
        if git merge-base --is-ancestor "$sha" HEAD 2>/dev/null; then
            print_warning "Skipping ${sha:0:9} — already present on '$branch'."
        else
            to_apply+="$sha "
        fi
    done <<< "$resolved"
    if [[ -z "${to_apply// /}" ]]; then
        print_info "Nothing to backport — all requested commits are already on '$branch'."
        return 0
    fi

    print_info "Cherry-picking onto '$branch': $to_apply"
    # -x records "(cherry picked from commit <orig>)" so the backport is traceable
    # and can be rolled back later by its original SHA.
    # shellcheck disable=SC2086
    if ! git cherry-pick -x $to_apply; then
        echo ""
        if git rev-parse -q --verify CHERRY_PICK_HEAD >/dev/null 2>&1 && git diff --cached --quiet; then
            print_warning "A commit became empty (its change is already present on '$branch')."
            print_info "Skip it with:  git cherry-pick --skip"
            print_info "Or abort all:  git cherry-pick --abort"
        else
            print_error "Cherry-pick stopped (conflict)."
            print_info "Resolve the conflict, then: git cherry-pick --continue"
            print_info "Or abort with:              git cherry-pick --abort"
        fi
        print_info "Once the cherry-pick is committed, normalize tags/refs with:"
        print_info "  $0 -b $branch --force${PUSH_TO_REMOTE:+ -p}"
        return 1
    fi
    print_success "Cherry-pick applied."
    echo ""

    # Re-normalize tags/branch refs that the backported commit(s) may have reintroduced.
    print_info "Normalizing image tags / branch references in rdr/ ..."
    local updated_count=0
    while IFS= read -r -d '' file; do
        if update_file "$file" "$branch" "false"; then
            updated_count=$((updated_count + 1))
        fi
    done < <(find rdr -type f \( -name "*.yaml" -o -name "*.yml" \) -print0)

    if [[ $updated_count -gt 0 ]]; then
        echo ""
        print_info "Normalization changes:"
        git --no-pager diff rdr/
        echo ""
        read -p "Commit these normalization changes? (y/n): " -n 1 -r
        echo ""
        if [[ $REPLY =~ ^[Yy]$ ]]; then
            # Stamp a trailer per backported original SHA so the pair (content +
            # normalization) can be found and reverted by that SHA later.
            local trailer=""
            for sha in $to_apply; do
                trailer+="Backport-of: $sha"$'\n'
            done
            git add rdr/
            git commit -m "Normalize rdr/ image tags and branch refs to $branch after cherry-pick

- Re-applied create_rdr_release.sh transforms to backported commit(s)
- Only affects rdr/ directory

$trailer"
            print_success "Committed normalization for $updated_count file(s)."
        else
            print_warning "Normalization changes left uncommitted in the working tree."
            print_info "Review and commit them manually, or run: git checkout -- rdr/"
        fi
    else
        print_info "No tag/branch normalization needed (backport introduced none)."
    fi

    if [[ "$PUSH_TO_REMOTE" == "true" ]]; then
        echo ""
        print_info "Pushing '$branch' to origin..."
        if git push origin "$branch"; then
            print_success "Pushed '$branch' to origin."
        else
            print_error "Failed to push '$branch' to origin."
            return 1
        fi
    else
        echo ""
        print_info "To push this branch, run: git push origin $branch"
    fi

    echo ""
    print_success "Cherry-pick backport onto '$branch' complete!"
    return 0
}

# Undo ONLY a specific backport on the release branch, by its original SHA(s).
# Uses git revert (new commits, no history rewrite) so the branch stays safe for
# ArgoCD/ACM to keep tracking. The rest of the branch is untouched.
run_cherry_pick_rollback() {
    local branch=$1
    local commits=$2
    local dry_run=$3

    _require_release_branch "$branch" || return 1

    # Validate the user's SHAs resolve in the repo at all.
    local resolved; resolved=$(_expand_commits "$commits")
    if [[ -z "$resolved" ]]; then
        print_error "No valid commit resolved from: $commits"
        return 1
    fi

    # Where to search for the backport commits (local branch, else origin/branch).
    local search_ref="$branch"
    if [[ "$cp_local" == "false" ]]; then
        git fetch origin "$branch" >/dev/null 2>&1 || true
        search_ref="origin/$branch"
    fi

    local targets; targets=$(_find_backport_targets "$search_ref" "$commits")
    if [[ -z "$targets" ]]; then
        print_error "Found no backport of [$commits] on '$branch'."
        print_info "It may have been applied without this tool's --cherry-pick, or already reverted."
        print_info "For a full-branch undo instead, use: $0 -b $branch --rollback"
        return 1
    fi

    echo ""
    print_info "Backport commit(s) to revert on '$branch' (newest first):"
    local t
    while IFS= read -r t; do
        [[ -z "$t" ]] && continue
        git --no-pager show -s --format='    %h %s' "$t"
    done <<< "$targets"
    echo ""

    if [[ "$dry_run" == "true" ]]; then
        print_warning "DRY RUN - nothing will be changed"
        print_info "Would 'git revert' the commit(s) above (no history rewrite), then"
        [[ "$PUSH_TO_REMOTE" == "true" ]] && print_info "push '$branch' to origin." \
            || print_info "leave the revert local (push manually or re-run with -p)."
        return 0
    fi

    _checkout_release_branch "$branch" || return 1
    if [[ -n $(git status -s) ]]; then
        print_error "Working tree is not clean. Commit or stash your changes first."
        git status -s
        return 1
    fi

    read -p "Revert the backport commit(s) above on '$branch'? (y/n): " -n 1 -r
    echo ""
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        print_info "Aborted by user."
        return 0
    fi

    # Revert newest-first so earlier reverts don't conflict with later ones.
    # shellcheck disable=SC2086
    if ! git revert --no-edit $targets; then
        echo ""
        if git rev-parse -q --verify REVERT_HEAD >/dev/null 2>&1 && git diff --cached --quiet; then
            print_warning "A revert became empty (already undone)."
            print_info "Skip it with:  git revert --skip"
        else
            print_error "Revert stopped (conflict) — likely a later commit touched the same lines."
            print_info "Resolve, then: git revert --continue"
        fi
        print_info "Or abort all:  git revert --abort"
        return 1
    fi
    print_success "Reverted the backport on '$branch'."

    if [[ "$PUSH_TO_REMOTE" == "true" ]]; then
        echo ""
        print_info "Pushing '$branch' to origin..."
        if git push origin "$branch"; then
            print_success "Pushed '$branch' to origin."
        else
            print_error "Failed to push '$branch' to origin."
            return 1
        fi
    else
        echo ""
        print_info "To push this branch, run: git push origin $branch"
    fi

    echo ""
    print_info "Container image tags are NOT affected by this command."
    print_success "Backport rollback on '$branch' complete!"
    return 0
}

if [[ -n "$CHERRY_PICK" ]]; then
    if [[ "$ROLLBACK" == "true" ]]; then
        run_cherry_pick_rollback "$BRANCH_NAME" "$CHERRY_PICK" "$DRY_RUN"
    else
        run_cherry_pick "$BRANCH_NAME" "$CHERRY_PICK" "$DRY_RUN"
    fi
    exit $?
fi

# If dry run, just show what would be changed
if [[ "$DRY_RUN" == "true" ]]; then
    print_warning "DRY RUN MODE - No changes will be made"
    echo ""

    print_info "Searching for YAML files with ':latest' tag in rdr/ directory..."
    echo ""

    updated_count=0
    while IFS= read -r -d '' file; do
        if update_file "$file" "$BRANCH_NAME" "true"; then
            updated_count=$((updated_count + 1))
            echo ""
        fi
    done < <(find rdr -type f \( -name "*.yaml" -o -name "*.yml" \) -print0)

    # Image update summary
    echo ""
    print_info "=== Image Update Summary ==="
    echo ""

    print_success "Images that WILL be retagged to :${BRANCH_NAME}:"
    updated_images=$(
        {
            grep -rh "image:.*:latest" rdr/ --include="*.yaml" --include="*.yml" 2>/dev/null
            grep -rh "value:.*:latest" rdr/ --include="*.yaml" --include="*.yml" 2>/dev/null
        } | grep -v "quay.io/prometheus" | grep -v "^\s*#" \
          | sed -E "s/.*(image|value):[[:space:]]*//" \
          | sed "s/['\"]//g" \
          | sort -u
    )
    vm_images=$(
        grep -rh "url:.*docker://" rdr/ --include="*.yaml" --include="*.yml" 2>/dev/null \
          | grep -v "^\s*#" \
          | sed -E "s/.*url:[[:space:]]*//" \
          | sed "s/['\"]//g" | sed "s|docker://||" \
          | sort -u
    )
    if [[ -n "$updated_images" ]]; then
        echo "$updated_images" | while read -r img; do
            echo "    ${img} → ${img/:latest/:${BRANCH_NAME}}"
        done
    fi
    if [[ -n "$vm_images" ]]; then
        echo "$vm_images" | while read -r img; do
            case "$img" in
                *@sha256:*)
                    # Digest-pinned VM image: immutable, not retagged on the branch
                    echo "    ${img} (digest-pinned, unchanged)"
                    ;;
                *)
                    new_img=$(echo "$img" | sed "s/\(.*\):[^:]*$/\1:${BRANCH_NAME}/")
                    echo "    ${img} → ${new_img}"
                    ;;
            esac
        done
    fi
    if [[ -z "$updated_images" && -z "$vm_images" ]]; then
        echo "    (none)"
    fi

    echo ""
    print_info "Total files that would be updated: $updated_count"
    print_info "Run without -d flag to apply changes"
    exit 0
fi

# Branch existence was already validated (and gated by --force) at startup.
if git rev-parse --verify "$BRANCH_NAME" >/dev/null 2>&1; then
    print_warning "Reusing existing local branch '$BRANCH_NAME' (--force)."
    git checkout "$BRANCH_NAME"
else
    # Create new branch
    print_info "Creating new branch: $BRANCH_NAME"
    git checkout -b "$BRANCH_NAME"
    print_success "Branch created and checked out"
fi

echo ""
print_info "Updating image tags in rdr/ directory..."
echo ""

# Find all YAML files in rdr/ directory and update them
updated_count=0
while IFS= read -r -d '' file; do
    if update_file "$file" "$BRANCH_NAME" "false"; then
        updated_count=$((updated_count + 1))
    fi
done < <(find rdr -type f \( -name "*.yaml" -o -name "*.yml" \) -print0)

echo ""
if [[ $updated_count -eq 0 ]]; then
    print_warning "No files were updated. All images may already be using the correct tag."
    exit 0
fi

print_success "Updated $updated_count file(s)"
echo ""

# Show git diff
print_info "Changes made:"
git diff rdr/

echo ""
read -p "Do you want to commit these changes? (y/n): " -n 1 -r
echo ""

if [[ ! $REPLY =~ ^[Yy]$ ]]; then
    print_warning "Changes not committed. You can review and commit manually."
    print_info "To abandon this release instead, run: $0 -b $BRANCH_NAME --rollback"
    exit 0
fi

# Commit changes
print_info "Committing changes..."
git add rdr/
git commit -m "Update RDR workload images to use $BRANCH_NAME tag

- Updated all image tags from :latest to :$BRANCH_NAME
- Only affects rdr/ directory
- Automated update via create_rdr_release.sh"

print_success "Changes committed"

# Push to remote if requested
if [[ "$PUSH_TO_REMOTE" == "true" ]]; then
    echo ""
    print_info "Pushing branch to remote..."

    if git push -u origin "$BRANCH_NAME"; then
        print_success "Branch pushed to remote successfully"
    else
        print_error "Failed to push to remote"
        exit 1
    fi
fi

echo ""
print_success "Release branch '$BRANCH_NAME' created successfully!"
echo ""
print_info "Summary:"
echo "  - Branch: $BRANCH_NAME"
echo "  - Files updated: $updated_count"
echo "  - Changes committed: Yes"
echo "  - Pushed to remote: $PUSH_TO_REMOTE"
echo ""

if [[ "$PUSH_TO_REMOTE" == "false" ]]; then
    print_info "To push this branch to remote, run:"
    echo "  git push -u origin $BRANCH_NAME"
fi

print_success "Done!"
