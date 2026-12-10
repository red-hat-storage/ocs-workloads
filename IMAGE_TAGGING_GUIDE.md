# Container Image Tagging Guide for RDR Releases

Before creating a release branch with the `create_rdr_release.sh` script, you must ensure all container images are properly tagged and pushed to Quay.io with the release tag.

## Required Images to Tag

The following **8 container images** are used in the `rdr/` workloads and must be tagged with your release version:

### Images in quay.io/ocsci/ (3 images)

1. **quay.io/ocsci/rdr-ocs-workload**
   - Current: `quay.io/ocsci/rdr-ocs-workload:latest`
   - Release: `quay.io/ocsci/rdr-ocs-workload:release-4.17`
   - Used in: Busybox workloads
   - Files: Multiple busybox deployment YAML files

2. **quay.io/ocsci/filebrowser**
   - Current: `quay.io/ocsci/filebrowser:latest`
   - Release: `quay.io/ocsci/filebrowser:release-4.17`
   - Used in: File browser workload
   - Files: file-browser deployment files

3. **quay.io/ocsci/cirros-dd**
   - Current: `quay.io/ocsci/cirros-dd:0.6.3` or `:latest`
   - Release: `quay.io/ocsci/cirros-dd:release-4.17`
   - Used in: VM workloads (containerDisk)
   - Files: VirtualMachine and DataVolume YAML files

### Images in quay.io/prsurve/ (5 images)

4. **quay.io/ocsci/mongodb_rdr**
   - Current: `quay.io/ocsci/mongodb_rdr:latest`
   - Release: `quay.io/ocsci/mongodb_rdr:release-4.17`
   - Used in: MongoDB workloads
   - Files: mongodb and mongodb-cephfs deployment files

5. **quay.io/ocsci/mongodb_data_write**
   - Current: `quay.io/ocsci/mongodb_data_write:latest`
   - Release: `quay.io/ocsci/mongodb_data_write:release-4.17`
   - Used in: MongoDB IO writer workloads
   - Files: mongodb io_writer files

6. **quay.io/ocsci/mysql**
   - Current: `quay.io/ocsci/mysql:latest`
   - Release: `quay.io/ocsci/mysql:release-4.17`
   - Used in: MySQL workloads
   - Files: mysql deployment files

7. **quay.io/ocsci/mysql_data_write**
   - Current: `quay.io/ocsci/mysql_data_write:latest`
   - Release: `quay.io/ocsci/mysql_data_write:release-4.17`
   - Used in: MySQL IO writer workloads
   - Files: mysql io_writer files

8. **quay.io/ocsci/filebrowser_data_write**
   - Current: `quay.io/ocsci/filebrowser_data_write:latest`
   - Release: `quay.io/ocsci/filebrowser_data_write:release-4.17`
   - Used in: File browser client workloads
   - Files: file-browser deployment files

### Complex-workloads images in quay.io/ocsci/ (7 images)

Upstream community images (postgres, redis, rabbitmq, python, curl, nginx, kafka)
mirrored into our own `quay.io/ocsci` org so they are not subject to Docker Hub
rate limits or flaky community mirrors. They are pinned by digest in their
kustomize `images:` blocks and, because they live in our org, are re-tagged to
`:release-X` like every other `ocsci` image.

9.  **quay.io/ocsci/postgres** — `:16` (mirror of `postgres:16`)
10. **quay.io/ocsci/redis** — `:7.4` (mirror of `redis:7.4`)
11. **quay.io/ocsci/rabbitmq** — `:4.1-management` (mirror of `rabbitmq:4.1-management`)
12. **quay.io/ocsci/python** — `:3.12-slim` (mirror of `python:3.12-slim`)
13. **quay.io/ocsci/curl** — `:8.11.1` (mirror of `curlimages/curl:8.11.1`)
14. **quay.io/ocsci/nginx-unprivileged** — `:1.27-alpine` (mirror of `nginxinc/nginx-unprivileged:1.27-alpine`)
15. **quay.io/ocsci/kafka** — `:3.9.1` (mirror of `apache/kafka:3.9.1`)

### External Images (Optional - not tagged)

16. **quay.io/prometheus/busybox**
   - Current: `quay.io/prometheus/busybox:latest`
   - Release: Not required (external image)
   - Note: This is an external Prometheus image in a registry we don't control. You don't need to tag this unless you want to pin a specific version.

---

## Important: Release Naming Convention

**All release tags MUST start with `release-`**

Examples:
- ✅ `release-4.17`
- ✅ `release-4.18`
- ✅ `release-5.0`
- ❌ `v4.17` (invalid)
- ❌ `4.17` (invalid)

This is enforced by the `tag_images.sh` script.

## Digest Pinning (source of truth)

Workload images are **pinned by immutable digest**, not by the moving `:latest` tag.
Each kustomization that owns resources carries an `images:` transformer block, e.g.:

```yaml
images:
- name: quay.io/ocsci/rdr-ocs-workload
  newTag: latest                 # tag the digest was resolved from (metadata)
  digest: sha256:14538cba…        # what the node actually pulls (immutable)
```

At render time kustomize rewrites every matching `image:` to `name:latest@sha256:…`.
The manifests may still say `:latest`, but the digest is what deploys. VM containerDisk
images are pinned the same way in their `url:` field: `docker://quay.io/ocsci/cirros-dd@sha256:…`.

**Why:** failover/relocate must run the exact same build on both clusters; `:latest`
can drift between them and produce false integrity results. Digests also work with
disconnected `ImageDigestMirrorSet` mirrors.

## Automatic Image Detection

The `tag_images.sh` and `verify_images.sh` scripts **automatically detect** all container images in the `rdr/` directory. You don't need to manually update the scripts when adding new images!

**How it works:**
1. Scripts read the pinned digests from every kustomize `images:` block (via `yq`)
   and from digest-pinned VM `url:` fields — this is the source of truth.
2. Exclude external images we don't control (`quay.io/prometheus/*`).
3. `tag_images.sh` copies each `name@sha256:<digest>` to `name:release-X`
   (`skopeo copy --all`, preserving multi-arch), so the release tag is guaranteed
   to match exactly the digest master tested — even if `:latest` has since moved.
4. `verify_images.sh` confirms `name:release-X` exists **and** that its manifest-list
   digest equals the pinned digest.

**Requirement:** `yq` (mikefarah v4) must be installed, in addition to `skopeo`.

**Detected Image Types:**
- ✅ Standard container images (Deployments, Pods)
- ✅ VM containerDisk images (VirtualMachines, DataVolumes)
- ✅ Images with `:latest` tag
- ✅ Images with specific version tags (e.g., `:0.6.3`)

**Multi-Architecture Support:**
- ✅ **skopeo**: Uses `--all` flag to preserve all architectures (amd64, arm64, etc.)
- ✅ **docker/podman**: Preserves multi-arch manifests by default
- ✅ All architectures are maintained in the release tag

**Benefits:**
- ✅ No manual script updates needed when adding new images
- ✅ Automatically stays in sync with your workloads
- ✅ Handles both container and VM images
- ✅ Handles images with any tag (not just :latest)
- ✅ Preserves multi-architecture manifests
- ✅ Reduces maintenance overhead

---

## Quick Reference Checklist

For release **release-4.17**, tag and push these images:

### Required Images (8 total)

- [ ] `quay.io/ocsci/rdr-ocs-workload:release-4.17`
- [ ] `quay.io/ocsci/filebrowser:release-4.17`
- [ ] `quay.io/ocsci/cirros-dd:release-4.17`
- [ ] `quay.io/ocsci/mongodb_rdr:release-4.17`
- [ ] `quay.io/ocsci/mongodb_data_write:release-4.17`
- [ ] `quay.io/ocsci/mysql:release-4.17`
- [ ] `quay.io/ocsci/mysql_data_write:release-4.17`
- [ ] `quay.io/ocsci/filebrowser_data_write:release-4.17`

---

## How to Tag and Push Images

### Method 1: Using Docker CLI

```bash
# Set your release version
RELEASE_TAG="release-4.17"

# For each image, pull latest, tag, and push
# Example for rdr-ocs-workload:

# 1. Pull the latest image
docker pull quay.io/ocsci/rdr-ocs-workload:latest

# 2. Tag it with the release version
docker tag quay.io/ocsci/rdr-ocs-workload:latest quay.io/ocsci/rdr-ocs-workload:${RELEASE_TAG}

# 3. Push the tagged image
docker push quay.io/ocsci/rdr-ocs-workload:${RELEASE_TAG}
```

### Method 2: Using Podman CLI

```bash
# Set your release version
RELEASE_TAG="release-4.17"

# For each image, pull latest, tag, and push
# Example for rdr-ocs-workload:

# 1. Pull the latest image
podman pull quay.io/ocsci/rdr-ocs-workload:latest

# 2. Tag it with the release version
podman tag quay.io/ocsci/rdr-ocs-workload:latest quay.io/ocsci/rdr-ocs-workload:${RELEASE_TAG}

# 3. Push the tagged image
podman push quay.io/ocsci/rdr-ocs-workload:${RELEASE_TAG}
```

### Method 3: Using Skopeo (No Local Pull Required)

```bash
# Set your release version
RELEASE_TAG="release-4.17"

# Copy directly from :latest to :release tag without pulling locally
skopeo copy \
  docker://quay.io/ocsci/rdr-ocs-workload:latest \
  docker://quay.io/ocsci/rdr-ocs-workload:${RELEASE_TAG}
```

---

## Automated Tagging Script

Here's a helper script to tag all images at once:

### Using Docker:

```bash
#!/bin/bash
RELEASE_TAG="release-4.17"

# List of images to tag (Note: Scripts now auto-detect, this is just an example)
images=(
  "quay.io/ocsci/rdr-ocs-workload"
  "quay.io/ocsci/filebrowser"
  "quay.io/ocsci/cirros-dd"
  "quay.io/ocsci/mongodb_rdr"
  "quay.io/ocsci/mongodb_data_write"
  "quay.io/ocsci/mysql"
  "quay.io/ocsci/mysql_data_write"
  "quay.io/ocsci/filebrowser_data_write"
)

for image in "${images[@]}"; do
  echo "Processing: $image"
  docker pull ${image}:latest
  docker tag ${image}:latest ${image}:${RELEASE_TAG}
  docker push ${image}:${RELEASE_TAG}
  echo "✓ Tagged and pushed: ${image}:${RELEASE_TAG}"
  echo ""
done

echo "All images tagged successfully!"
```

### Using Skopeo (Faster - No Local Pull):

```bash
#!/bin/bash
RELEASE_TAG="release-4.17"

# List of images to tag (Note: Scripts now auto-detect, this is just an example)
images=(
  "quay.io/ocsci/rdr-ocs-workload"
  "quay.io/ocsci/filebrowser"
  "quay.io/ocsci/cirros-dd"
  "quay.io/ocsci/mongodb_rdr"
  "quay.io/ocsci/mongodb_data_write"
  "quay.io/ocsci/mysql"
  "quay.io/ocsci/mysql_data_write"
  "quay.io/ocsci/filebrowser_data_write"
)

for image in "${images[@]}"; do
  echo "Processing: $image"
  skopeo copy \
    docker://${image}:latest \
    docker://${image}:${RELEASE_TAG}
  echo "✓ Tagged and pushed: ${image}:${RELEASE_TAG}"
  echo ""
done

echo "All images tagged successfully!"
```

---

## Verification

After tagging all images, verify they exist in Quay:

```bash
RELEASE_TAG="release-4.17"

# Verify each image exists
skopeo inspect docker://quay.io/ocsci/rdr-ocs-workload:${RELEASE_TAG}
skopeo inspect docker://quay.io/ocsci/filebrowser:${RELEASE_TAG}
skopeo inspect docker://quay.io/ocsci/cirros-dd:${RELEASE_TAG}
skopeo inspect docker://quay.io/ocsci/mongodb_rdr:${RELEASE_TAG}
skopeo inspect docker://quay.io/ocsci/mongodb_data_write:${RELEASE_TAG}
skopeo inspect docker://quay.io/ocsci/mysql:${RELEASE_TAG}
skopeo inspect docker://quay.io/ocsci/mysql_data_write:${RELEASE_TAG}
skopeo inspect docker://quay.io/ocsci/filebrowser_data_write:${RELEASE_TAG}
```

Or check manually in Quay.io web interface:
- https://quay.io/repository/ocsci/rdr-ocs-workload?tab=tags
- https://quay.io/repository/ocsci/filebrowser?tab=tags
- https://quay.io/repository/prsurve/mongodb_rdr?tab=tags
- https://quay.io/repository/prsurve/mongodb_data_write?tab=tags
- https://quay.io/repository/prsurve/mysql?tab=tags
- https://quay.io/repository/prsurve/mysql_data_write?tab=tags
- https://quay.io/repository/prsurve/filebrowser_data_write?tab=tags

---

## Complete Release Workflow

Follow these steps in order:

1. **Build and Tag Container Images** (This Guide)
   ```bash
   # Tag all 7 required images in Quay with the release version
   ./tag_images.sh  # Using the automated script above
   ```

2. **Verify Images Exist**
   ```bash
   # Verify all images are available in Quay
   skopeo inspect docker://quay.io/ocsci/rdr-ocs-workload:release-4.17
   # ... repeat for all images
   ```

3. **Create Release Branch** (Use `create_rdr_release.sh`)
   ```bash
   # Preview changes
   ./create_rdr_release.sh -b release-4.17 -d

   # Create release branch and update YAML files
   ./create_rdr_release.sh -b release-4.17 -p
   ```

4. **Test Deployment**
   - Deploy workloads from the new release branch
   - Verify they use the correct image tags
   - Ensure all functionality works as expected

---

## Important Notes

- **Timing**: Always tag and push container images to Quay BEFORE running the `create_rdr_release.sh` script
- **Permissions**: Ensure you have push permissions to the Quay repositories
- **External Images**: `quay.io/prometheus/busybox` is external, digest-pinned, and doesn't need to be tagged. The complex-workloads images are mirrored under `quay.io/ocsci/*` and ARE tagged like the other `ocsci` images.
- **Verification**: Always verify images exist in Quay before updating YAML files
- **Consistency**: Use the exact same release tag for all images and the git branch
- **Digests are the source of truth**: `tag_images.sh` copies from the pinned
  `@sha256:` digest (not `:latest`). The manual `:latest`-based CLI examples below are
  fallbacks; prefer the automated script so `:release-X` matches the tested digest.
- **Digests are never hand-edited**: pins are updated by automation (`hack/update_digests.sh`
  / the nightly digest workflow), and CI fails if pins are stale or inconsistent.
- **`create_rdr_release.sh`** flips `newTag: latest` → `newTag: release-X` in the
  `images:` blocks (keeping the digest), and leaves digest-pinned VM `url:` fields untouched.

---

## Image Source Repositories

If you need to rebuild images from source:

- **rdr-ocs-workload**: Check your team's repository for build instructions
- **mongodb_rdr**: Check your team's repository for build instructions
- **mysql**: Check your team's repository for build instructions
- **filebrowser**: Check your team's repository for build instructions
- **data_write containers**: Check your team's repository for build instructions

Contact your team lead if you're unsure about image build processes.
