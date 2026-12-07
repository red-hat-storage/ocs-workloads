# RDR Release Management Guide

This guide explains the complete workflow for creating RDR releases, including tagging container images and updating YAML configurations.

## Overview

Creating a release involves two main steps:

1. **Tag Container Images** - Tag and push 7 container images to Quay.io
2. **Create Release Branch** - Create git branch and update YAML files

The repository provides three scripts to automate this process:
- `tag_images.sh` - Tag and push container images to Quay
- `verify_images.sh` - Verify images exist in Quay before release
- `create_rdr_release.sh` - Create git branch and update YAML files

## Prerequisites

- You must be in the repository root directory
- Git repository must be initialized
- `rdr/` directory must exist
- **IMPORTANT**: Container images must be tagged in Quay BEFORE creating the release branch
- You need push permissions to Quay repositories:
  - `quay.io/ocsci/*` (3 images)
  - `quay.io/prsurve/*` (5 images)
- **Authentication**: Login to Quay.io before running image tagging:
  ```bash
  # Login to Quay.io (credentials will be cached)
  skopeo login quay.io
  # OR
  docker login quay.io
  # OR
  podman login quay.io
  ```

## Quick Start - Complete Workflow

For a new release (e.g., `release-4.17`), follow these steps in order:

### Step 1: Tag Container Images in Quay

```bash
# Option A: Automatic (recommended)
./tag_images.sh -t release-4.17

# Option B: Dry-run first to preview
./tag_images.sh -t release-4.17 -d
./tag_images.sh -t release-4.17

# Option C: Use different method (docker/podman instead of skopeo)
./tag_images.sh -t release-4.17 -m docker
```

### Step 2: Verify Images Exist in Quay

```bash
./verify_images.sh -t release-4.17
```

### Step 3: Create Release Branch and Update YAML Files

```bash
# Preview what will change
./create_rdr_release.sh -b release-4.17 -d

# Create the release branch
./create_rdr_release.sh -b release-4.17

# Or create and push in one command
./create_rdr_release.sh -b release-4.17 -p
```

### Step 4: Test and Deploy

Deploy workloads from the release branch and verify everything works correctly.

---

## Detailed Usage

### Container Image Tagging (`tag_images.sh`)

This script **automatically detects and tags** all container images found in the `rdr/` directory. It reads the **pinned `@sha256:` digests** (the source of truth) from kustomize `images:` blocks and digest-pinned VM `url:` fields, and copies each digest to `:RELEASE_TAG`, so the release tag always matches exactly the build master tested. No manual updates needed when adding new images!

> **Requires `yq`** (mikefarah v4) in addition to your tagging tool (skopeo/docker/podman).

**Usage:**
```bash
./tag_images.sh -t RELEASE_TAG [-m METHOD] [-a AUTHFILE] [-d]
```

**Options:**
- `-t, --tag TAG_NAME` - Release tag (required, e.g., release-4.17)
- `-m, --method METHOD` - Tagging method: docker, podman, or skopeo (default: skopeo)
- `-a, --authfile FILE` - Path to authentication file for skopeo (optional)
- `--insecure-policy` - Skip signature verification for skopeo (use if you get trust policy errors)
- `-d, --dry-run` - Preview what would be done without making changes
- `-h, --help` - Show help message

**Examples:**
```bash
# Tag using skopeo (fastest, recommended)
./tag_images.sh -t release-4.17

# Tag using docker
./tag_images.sh -t release-4.17 -m docker

# Tag with custom auth file
./tag_images.sh -t release-4.17 -a ~/.docker/config.json

# Preview what would be tagged
./tag_images.sh -t release-4.17 -d
```

**Authentication:**
By default, skopeo uses cached credentials from `skopeo login quay.io`. You can optionally provide a custom authentication file:
```bash
# Using default cached credentials
skopeo login quay.io
./tag_images.sh -t release-4.17

# Using custom auth file
./tag_images.sh -t release-4.17 -a ~/.docker/config.json
./tag_images.sh -t release-4.17 -a ${XDG_RUNTIME_DIR}/containers/auth.json
```

**How Auto-Detection Works:**
- Reads pinned digests from every kustomize `images:` block (via `yq`) — the source of truth
- Reads digest-pinned VM containerDisk images from `url: docker://…@sha256:…` fields
- Copies each `name@sha256:<digest>` to `name:RELEASE_TAG` (never from the moving `:latest`)
- Fails fast if one image name is pinned to conflicting digests across `rdr/`
- Excludes external images (e.g., `quay.io/prometheus/*`)
- Shows you the complete list before tagging

**Example Output:**
```
[INFO] Scanning rdr/ directory for container images...
[SUCCESS] Found 8 unique image(s) to tag

[INFO] Images to be tagged:
  - quay.io/ocsci/cirros-dd@sha256:90af9a70… → quay.io/ocsci/cirros-dd:release-4.17
  - quay.io/ocsci/filebrowser@sha256:… → quay.io/ocsci/filebrowser:release-4.17
  - quay.io/ocsci/rdr-ocs-workload@sha256:14538cba… → quay.io/ocsci/rdr-ocs-workload:release-4.17
  - quay.io/ocsci/filebrowser_data_write@sha256:… → ...
  [and more...]
```

**Multi-Architecture Preservation:**
- ✅ **skopeo** (recommended): Uses `--all` flag to copy all architectures
- ✅ **docker/podman**: Preserves multi-arch manifests by default
- ✅ All architectures (amd64, arm64, etc.) are maintained in release tags

**Benefits:**
- ✅ Automatically stays synchronized with your workloads
- ✅ No script updates needed when adding new images
- ✅ Handles images with any tag (not just :latest)
- ✅ Preserves multi-architecture images
- ✅ Reduces manual maintenance

See [IMAGE_TAGGING_GUIDE.md](IMAGE_TAGGING_GUIDE.md) for detailed information.

---

### Image Verification (`verify_images.sh`)

This script verifies that all required container images exist in Quay with the specified release tag.

This script **automatically detects and verifies** that all container images exist in Quay.io before creating the release. It scans the same images found in the `rdr/` directory.

**Usage:**
```bash
./verify_images.sh -t RELEASE_TAG [OPTIONS]
```

**Options:**
- `-t, --tag TAG_NAME` - Release tag to verify (required)
- `-a, --authfile FILE` - Path to authentication file for skopeo (optional)
- `--platform PLATFORM` - Platform to check: auto (default), amd64, arm64
- `-d, --debug` - Show detailed diagnostic information for missing images
- `-h, --help` - Show help message

**Examples:**
```bash
# Basic verification
./verify_images.sh -t release-4.17

# Verify with debug information
./verify_images.sh -t release-4.17 --debug

# Verify specific platform (amd64/x86_64)
./verify_images.sh -t release-4.17 --platform amd64

# With custom auth file
./verify_images.sh -t release-4.17 -a ~/.docker/config.json
```

**Platform Support:**
- `auto` (default): Uses linux/amd64, works well on macOS with Apple Silicon
- `amd64`: Explicitly verify linux/amd64 (x86_64) images
- `arm64`: Explicitly verify linux/arm64 images

**Requirements:**
- `skopeo` must be installed
  - macOS: `brew install skopeo`
  - RHEL/Fedora: `dnf install skopeo`
  - Ubuntu: `apt install skopeo`

---

### Release Branch Creation (`create_rdr_release.sh`)

### Basic Usage

Create a release branch and update images:
```bash
./create_rdr_release.sh -b release-4.17
```

### Dry Run (Preview Changes)

See what would be changed without making any modifications:
```bash
./create_rdr_release.sh -b release-4.17 -d
```

### Create and Push to Remote

Create the release branch and immediately push to remote:
```bash
./create_rdr_release.sh -b release-4.17 -p
```

## Command Options

| Option | Short | Description |
|--------|-------|-------------|
| `--branch` | `-b` | Release branch name (required) |
| `--push` | `-p` | Push changes to remote repository |
| `--dry-run` | `-d` | Show what would be changed without making changes |
| `--force` | `-f` | Reuse an existing release branch (re-apply transforms) |
| `--rollback` | `-r` | Delete the release branch (local and, after confirm, remote) |
| `--cherry-pick COMMITS` | | Backport commit(s) onto an existing release branch, then re-normalize tags/refs |
| `--help` | `-h` | Show help message |

## What Gets Updated

The script updates **five types of references** in all YAML files within the `rdr/` directory:

### 1. Container Image Tags & Digest Pins

Workload images are **pinned by digest** in kustomize `images:` blocks. The digest is
the immutable source of truth (what actually gets pulled); the tag is cosmetic metadata.
The script flips the `newTag` and the visible `image:` tag, but **leaves the digest
unchanged**:

**Before:**
```yaml
# deployment
image: quay.io/ocsci/rdr-ocs-workload:latest
# kustomization.yaml
images:
- name: quay.io/ocsci/rdr-ocs-workload
  newTag: latest
  digest: sha256:14538cba…
```

**After (for branch `release-4.17`):**
```yaml
# deployment
image: quay.io/ocsci/rdr-ocs-workload:release-4.17
# kustomization.yaml
images:
- name: quay.io/ocsci/rdr-ocs-workload
  newTag: release-4.17
  digest: sha256:14538cba…      # unchanged — still deploys the exact tested build
```

At render time kustomize produces `…:release-4.17@sha256:14538cba…`, so the release
branch pulls the same digest master tested, just under a stable release tag.

### 1b. VM ContainerDisk Images

VM `url:` fields are **digest-pinned** and are **left unchanged** by the script — a
digest is already immutable, so there is nothing to flip:

```yaml
url: docker://quay.io/ocsci/cirros-dd@sha256:90af9a70…   # unchanged across releases
```

### 2. ApplicationSet Target Revision

**Before:**
```yaml
spec:
  template:
    spec:
      source:
        repoURL: https://github.com/red-hat-storage/ocs-workloads.git
        targetRevision: master
```

**After (for branch `release-4.17`):**
```yaml
spec:
  template:
    spec:
      source:
        repoURL: https://github.com/red-hat-storage/ocs-workloads.git
        targetRevision: release-4.17
```

### 3. Subscription Git Branch Annotations

**Before:**
```yaml
metadata:
  annotations:
    apps.open-cluster-management.io/git-branch: master
    apps.open-cluster-management.io/github-branch: master
```

**After (for branch `release-4.17`):**
```yaml
metadata:
  annotations:
    apps.open-cluster-management.io/git-branch: release-4.17
    apps.open-cluster-management.io/github-branch: release-4.17
```

### 4. GitHub Raw Content URLs

**Before:**
```yaml
value: ["wget https://raw.githubusercontent.com/red-hat-storage/ocs-workloads/master/rdr/busybox/scripts/kernel_untar.sh ..."]
```

**After (for branch `release-4.17`):**
```yaml
value: ["wget https://raw.githubusercontent.com/red-hat-storage/ocs-workloads/release-4.17/rdr/busybox/scripts/kernel_untar.sh ..."]
```

### Images Affected

The script flips the visible tag and `newTag` (digests stay pinned) for all images
found in `rdr/`, including:
- `quay.io/ocsci/rdr-ocs-workload`
- `quay.io/ocsci/mongodb_rdr`
- `quay.io/ocsci/mysql`
- `quay.io/ocsci/filebrowser_data_write`
- `quay.io/ocsci/filebrowser`
- `quay.io/ocsci/mongodb_data_write`
- `quay.io/ocsci/mysql_data_write`
- And any other image with an `images:` block (digest preserved)

Digest-pinned VM `url:` images (e.g. `quay.io/ocsci/cirros-dd@sha256:…`) are left
unchanged, and external images (e.g. `quay.io/prometheus/busybox`) are never retagged.

## Workflow Examples

### Example 1: Create Release 4.17

```bash
# Step 1: Preview changes
./create_rdr_release.sh -b release-4.17 -d

# Step 2: Create branch and update images
./create_rdr_release.sh -b release-4.17

# Step 3: Review the changes
git diff

# Step 4: Push to remote (if you didn't use -p flag)
git push -u origin release-4.17
```

### Example 2: Quick Release and Push

```bash
# Create branch, update images, commit, and push in one command
./create_rdr_release.sh -b release-4.18 -p
```

### Example 3: Update Existing Branch

If the branch already exists locally, the script will ask if you want to:
- Switch to the existing branch
- Update the image tags
- Commit changes

## Script Output

The script provides colored output:
- 🔵 **BLUE [INFO]**: Informational messages
- 🟢 **GREEN [SUCCESS]**: Successful operations
- 🟡 **YELLOW [WARNING]**: Warnings (existing branches, uncommitted changes)
- 🔴 **RED [ERROR]**: Errors that stop execution

## Safety Features

1. **Uncommitted Changes Check**: Warns if you have uncommitted changes
2. **Existing Branch Check**: Asks for confirmation if branch already exists
3. **Dry Run Mode**: Preview changes before applying them
4. **Commit Confirmation**: Asks before committing changes
5. **Change Review**: Shows git diff before committing
6. **Rollback**: `--rollback` on both scripts (see below)

## Backporting a Fix to an Existing Release Branch

When a fix lands on `master` after a release branch was cut, **do not re-cut the branch** —
re-running `create_rdr_release.sh -b release-4.17` from scratch would branch off *today's*
`master` and drag in every unrelated change merged since the release, silently altering what
the release deploys.

Instead, backport only the specific commit(s) with `--cherry-pick`. It operates on the
**existing** release branch (never creates or re-cuts it): it checks the branch out,
cherry-picks the chosen commit(s), then re-runs the same transform pass so any `:latest` /
`master` references the fix reintroduced are normalized to `:release-4.17`.

```bash
# 1. (If the fix adds a NEW image) make sure its tag exists in Quay first
./tag_images.sh -t release-4.17

# 2. Preview the backport
./create_rdr_release.sh -b release-4.17 --cherry-pick <fix-sha> -d

# 3. Apply it (single commit, a comma-separated list, or a range), then push
./create_rdr_release.sh -b release-4.17 --cherry-pick <fix-sha> -p
./create_rdr_release.sh -b release-4.17 --cherry-pick <sha1>,<sha2> -p
./create_rdr_release.sh -b release-4.17 --cherry-pick <sha1>..<sha2> -p
```

Notes:
- The release branch intentionally diverges from `master`, so a cherry-pick may conflict.
  The script stops cleanly and prints the `git cherry-pick --continue` / `--abort` steps;
  after resolving, re-run `-b release-4.17 --force` to normalize tags/refs.
- The backported fix is committed first (preserving authorship) with a
  `(cherry picked from commit <sha>)` provenance line; normalization is a separate follow-up
  commit (tagged `Backport-of: <sha>`) that you confirm before it is created.
- Commits already present on the branch are skipped (no empty cherry-picks).
- The working tree must be clean, and a stale/diverged local branch is refused before any
  change (so you never backport onto the wrong base or hit a non-fast-forward push).

### Undoing only a backport

To remove a specific backport **without touching the rest of the release branch**, add
`--rollback` to the same `--cherry-pick` SHAs. It uses `git revert` (new commits, no history
rewrite) so ArgoCD/ACM keep tracking the branch safely — unlike the full-branch `--rollback`,
which deletes the branch.

```bash
# Preview which commits would be reverted (content commit + its normalization commit)
./create_rdr_release.sh -b release-4.17 --cherry-pick <fix-sha> --rollback -d

# Revert only that backport, then push
./create_rdr_release.sh -b release-4.17 --cherry-pick <fix-sha> --rollback -p
```

The backport is located by the original SHA via its `(cherry picked from commit …)` /
`Backport-of:` markers, so only its commits are reverted. Already-reverted backports are a
no-op, and if a later commit touched the same lines the revert stops cleanly with
`git revert --continue` / `--abort` guidance. (Image tags in Quay are not affected — use
`./tag_images.sh -t release-4.17 --rollback` for those.)

## Rolling Back a Release

Each part of a release has its own rollback. Both commands support `-d` to preview.

| What | Command | Effect |
|---|---|---|
| A single backport (keep the branch) | `./create_rdr_release.sh -b release-4.17 --cherry-pick <sha> --rollback` | `git revert`s only that backport's commits; the rest of the branch is untouched (see "Undoing only a backport" above) |
| Release branch (local + remote) | `./create_rdr_release.sh -b release-4.17 --rollback` | Switches to `master`/`main` if needed, deletes the local branch, then asks separately before deleting `origin/release-4.17` |
| Quay image tags | `./tag_images.sh -t release-4.17 --rollback` | Restores each `:release-4.17` to the digest it had before, or removes it if it did not exist |

Recommended order: roll back the branch first (nothing should point at it), then the image tags.

**How image rollback works**
- Before overwriting a tag, `tag_images.sh` records its current digest in `.release-backups/release-4.17.txt` (git-ignored, local to the machine that ran the script).
- Re-running the script never overwrites an existing entry, so the backup always holds the state from before the first attempt.
- If the current state of a tag cannot be read (auth/network error), that image is skipped rather than overwritten un-backed-up.
- Restoring works only while Quay still holds the old manifest (time-machine / garbage-collection policy). Otherwise use the tag history in the Quay UI.
- Tags that did not exist before are removed through the Quay API when `QUAY_API_TOKEN` is set (OAuth token with `repo:write`); otherwise they are listed for manual removal. `skopeo delete` is deliberately not used because it deletes by manifest digest and could remove the source tags sharing that manifest.
- Requires `skopeo`. With `-m docker|podman` the backup is still taken if `skopeo` is installed.

**Undoing a rollback**
- Branch: after deleting, `create_rdr_release.sh --rollback` prints (and saves to `.release-backups/release-4.17.branch`) the exact commands to restore it, e.g. `git branch release-4.17 <sha>` and `git push origin <sha>:refs/heads/release-4.17`. Re-running `./create_rdr_release.sh -b release-4.17 --push` also works if `master` has not changed.
- Images: the backup is kept as `.release-backups/release-4.17.txt.rolled-back`. Re-run `./tag_images.sh -t release-4.17` to re-create the tags from the digests pinned in `rdr/` on `master`.

**Rollback caveats**
- Deleting the remote branch breaks any ArgoCD ApplicationSet or ACM Subscription already pointing at it.
- `master`/`main` is never modified by the release scripts, so deleting the branch fully restores the repository.

## Troubleshooting

### "Not in a git repository"
- Make sure you're in the repository root directory
- Ensure the directory is a git repository (`git status` should work)

### "rdr/ directory not found"
- Navigate to the repository root where `rdr/` directory exists
- Run `ls rdr/` to verify the directory is present

### "No files were updated"
- All images may already be using the specified tag
- Verify that kustomization files in `rdr/` contain `images:` blocks with `newTag: latest`

### Branch Already Exists Remotely
- If you need to recreate the branch:
  ```bash
  git branch -D release-4.17
  ./create_rdr_release.sh -b release-4.17
  ```

### "Cannot use 'master' or 'main' as release branch name"
- You tried to use a reserved branch name
- `master` and `main` are reserved for main development branches
- Use a semantic release name instead: `release-4.17`, `release-4.18`, etc.

### "Cannot use 'latest' as release branch/tag name"
- You tried to use `latest` as a release name
- `latest` is the tag being replaced, not a valid release identifier
- Use a semantic version name: `release-4.17`, `release-4.18`, etc.

### "Branch/Tag name must start with 'release-'"
- You used a name that doesn't start with `release-`
- Examples: `v4.17`, `4.17`, `stable-2024`
- **Solution**: Add `release-` prefix: `release-4.17`, `release-4.18`, etc.
- This is a strict requirement to maintain consistency

### "Error loading trust policy" (Skopeo)
- **Error**: `FATA[0000] Error loading trust policy: invalid policy in...`
- **Cause**: Skopeo requires a trust policy file for signature verification
- **Solution**: Use the `--insecure-policy` flag to skip signature verification:
  ```bash
  ./tag_images.sh -t release-4.17 --insecure-policy
  ```
- **Note**: This is safe for trusted registries like Quay.io
- **Alternative**: Create a proper policy.json file (see `man containers-policy.json`)

## Best Practices

1. **Always use dry-run first**: `./create_rdr_release.sh -b BRANCH_NAME -d`
2. **Use semantic branch names**: `release-4.17`, `release-4.18`, etc.
3. **Commit your work first**: Ensure you have no uncommitted changes before running
4. **Review before pushing**: Use `git diff` to review changes before pushing to remote
5. **Coordinate with team**: Ensure your container images are built and pushed with the correct tag before creating the release branch

## Important Restrictions

To prevent common mistakes, the scripts **strictly validate** release names:

**📋 Naming Requirements:**
- ✅ **MUST** start with `release-`
- ✅ Follow the pattern: `release-X.XX` or `release-X.X`

**❌ Invalid names (will be rejected):**
- `master` or `main` - Reserved for main development branches
- `latest` - Reserved as the tag being replaced
- `v4.17` - Doesn't start with "release-"
- `stable-2024` - Doesn't start with "release-"
- `4.17` - Doesn't start with "release-"

**✅ Valid release names:**
- `release-4.17` ✓
- `release-4.18` ✓
- `release-5.0` ✓
- `release-4.17.1` ✓

**Example of validation:**
```bash
# Invalid: doesn't start with "release-"
$ ./create_rdr_release.sh -b v4.17
[ERROR] Branch name must start with 'release-'
[INFO] Current value: v4.17
[INFO] Valid examples: release-4.17, release-4.18, release-5.0, etc.

# Invalid: reserved name
$ ./create_rdr_release.sh -b latest
[ERROR] Cannot use 'latest' as release branch name!
[INFO] 'latest' is the tag being replaced, not a valid release name.
[INFO] Use a semantic release name like: release-4.17, release-4.18, etc.

# Valid: starts with "release-"
$ ./create_rdr_release.sh -b release-4.17
[INFO] Starting RDR release process for branch: release-4.17
✓ Validation passed
```

## Summary of Changes

When you run the script with branch `release-4.17`, it will:

1. ✅ Update container image tags `:latest` → `:release-4.17` and `newTag: latest` → `newTag: release-4.17` (digests preserved)
2. ✅ Leave digest-pinned VM containerDisk `url:` images unchanged (already immutable)
3. ✅ Update all ApplicationSet `targetRevision: master` → `targetRevision: release-4.17`
4. ✅ Update all Subscription git branch annotations from `master` → `release-4.17`
5. ✅ Update all GitHub raw URLs from `/master/` → `/release-4.17/`

This ensures that:
- Your container workloads use the correct versioned container images
- Your VM workloads use the correct versioned containerDisk images
- ArgoCD ApplicationSets pull from the correct Git branch
- ACM Subscriptions pull from the correct Git branch
- Scripts downloaded from GitHub come from the correct branch

## Additional Notes

- The script only affects files in the `rdr/` directory
- It preserves the directory structure and file formatting
- Works on both macOS and Linux
- All changes are tracked in git, so you can easily revert if needed
- The script is safe to run multiple times (idempotent)
