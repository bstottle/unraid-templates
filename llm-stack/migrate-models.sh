#!/bin/bash
# Run on the Unraid host (not in a container). Two steps, each asks before it changes anything it cannot undo.
#
#   bash migrate-models.sh            set up /mnt/cache/appdata/llm-stack and put the model files there
#   bash migrate-models.sh --cleanup  after llm-stack works: delete the old test containers' folders
#
# The model files are HARD-LINKED out of the Hugging Face cache when possible: instant, no extra disk space, and they stay
# when the old cache folder is deleted later. If a hard link is not possible (another file system, or another ZFS dataset)
# they are copied.
set -euo pipefail

NEW=/mnt/cache/appdata/llm-stack
OLD_LLAMA=/mnt/cache/appdata/llama/models
OLD_STRATA=/mnt/cache/appdata/strata
UNSLOTH_CACHE="$OLD_LLAMA/models--unsloth--Qwen4-35B-A3B-GGUF"
GGML_CACHE="$OLD_LLAMA/models--ggml-org--Qwen4-35B-A3B-GGUF"      # the Q4_K_M file used before MTP: no longer needed
OLD_MTP="$OLD_LLAMA/mtp/mtp-Qwen4-35B-A3B-Q8_0.gguf"

# SHA-256 of the model shards (the Hugging Face blob names of the files you downloaded). The MTP file has no published
# reference here (Strata builds its own drafter and pins a different file), so its hash is only printed.
SHA_SHARD1=df7f699db92f4950ec820c89925eb40d912ea6a4c3f0388610b37ffe8a9421e6
SHA_SHARD2=419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4

say()  { printf '\n== %s\n' "$*"; }
ask()  { local a; read -r -p "$1 [y/N] " a; [[ "$a" == [yY]* ]]; }
link_or_copy() {   # $1 source (may be a symlink), $2 target
  local src; src=$(readlink -f "$1")
  [ -f "$src" ] || { echo "missing: $1"; exit 1; }
  if [ -e "$2" ]; then echo "exists, kept: $2"; return; fi
  if ln "$src" "$2" 2>/dev/null; then echo "hard-linked: $2"; else echo "copying (no hard link possible): $2"; cp --reflink=auto "$src" "$2"; fi
}
verify() {         # $1 file, $2 expected sha256
  if printf '%s  %s\n' "$2" "$1" | sha256sum -c --quiet - 2>/dev/null; then echo "ok: $(basename "$1")"
  else echo "DIFFERENT from the expected hash: $(basename "$1") (a newer upload? it may still work; nothing was changed)"; fi
}

remove_old() {     # $1 folder, $2 description. A ZFS dataset (and its snapshots) is destroyed; a plain folder is deleted.
  local dir="$1" ds
  [ -e "$dir" ] || { echo "already gone: $dir"; return 0; }
  ds=$(findmnt -n -o SOURCE,FSTYPE --mountpoint "$dir" 2>/dev/null | awk '$2 == "zfs" {print $1}')
  if [ -n "$ds" ]; then
    echo; echo "$dir is the ZFS dataset $ds:"
    zfs list -t all -r -o name,used "$ds"
    echo "Snapshots keep the deleted data until they are destroyed too. Copies already replicated elsewhere (syncoid) are not touched."
    ask "Permanently destroy $ds and its snapshots ($2)?" || return 0
    zfs destroy -r "$ds" && echo "destroyed: $ds"
  else
    du -sh "$dir" 2>/dev/null || true
    ask "Permanently delete $dir ($2)?" || return 0
    if ! rm -rf -- "$dir"; then
      echo "Could not remove $dir. Containers that still mount it:"
      docker ps -a --format '{{.Names}}' | while read -r c; do
        docker inspect --format '{{.Name}}: {{range .Mounts}}{{.Source}} {{end}}' "$c"; done | grep -F "$dir" || echo "  (none)"
      grep -F " $dir " /proc/mounts || true
    fi
  fi
}

if [ "${1:-}" = "--cleanup" ]; then
  say "Old folders that llm-stack no longer uses"
  for c in qwen4-test strata-test; do
    if docker ps -a --format '{{.Names}}' | grep -qx "$c"; then echo "Container $c still exists; remove it first: docker rm -f $c"; exit 1; fi
  done
  echo "The model files in $NEW/models are hard links or copies, so they stay."
  remove_old "${OLD_LLAMA%/models}" "old llama.cpp appdata, including its Hugging Face cache"
  remove_old "$OLD_STRATA" "old Strata test data"
  say "Done."; df -h /mnt/cache; exit 0
fi

say "1. Folders in $NEW"
mkdir -p "$NEW/models/qwen4-35b-a3b/UD-Q4_K_XL" "$NEW/models/qwen4-35b-a3b/MTP" "$NEW/strata" "$NEW/config"
ls -d "$NEW"/*/

say "2. Model files (Unsloth UD-Q4_K_XL, both shards) and the MTP draft layer"
SNAP=$(ls -d "$UNSLOTH_CACHE"/snapshots/*/UD-Q4_K_XL 2>/dev/null | head -1) || true
[ -n "${SNAP:-}" ] || { echo "Not found: $UNSLOTH_CACHE/snapshots/*/UD-Q4_K_XL"; exit 1; }
for n in 1 2; do
  f="Qwen4-35B-A3B-UD-Q4_K_XL-0000${n}-of-00002.gguf"
  link_or_copy "$SNAP/$f" "$NEW/models/qwen4-35b-a3b/UD-Q4_K_XL/$f"
done
link_or_copy "$OLD_MTP" "$NEW/models/qwen4-35b-a3b/MTP/mtp-Qwen4-35B-A3B-Q8_0.gguf"

say "3. Check the files (reads ~38 GB once, a few minutes; Strata checks them again only during strata-setup)"
if ask "Verify SHA-256 now?"; then
  verify "$NEW/models/qwen4-35b-a3b/UD-Q4_K_XL/Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002.gguf" "$SHA_SHARD1"
  verify "$NEW/models/qwen4-35b-a3b/UD-Q4_K_XL/Qwen4-35B-A3B-UD-Q4_K_XL-00002-of-00002.gguf" "$SHA_SHARD2"
  echo "MTP file (no reference hash; the benchmark's draft acceptance is the real check): $(sha256sum "$NEW/models/qwen4-35b-a3b/MTP/mtp-Qwen4-35B-A3B-Q8_0.gguf" | cut -c1-64)"
fi

say "4. The model without MTP (ggml-org Q4_K_M)"
if [ -d "$GGML_CACHE" ]; then
  du -sh "$GGML_CACHE"
  ask "Permanently delete $GGML_CACHE?" && rm -rf -- "$GGML_CACHE" && echo "deleted"
else
  echo "not found (already gone): $GGML_CACHE"
fi

say "Done. Disk now:"; df -h /mnt/cache
cat <<EOF

Next:
  1. Install the llm-stack template (Docker tab -> Add Container -> Template), set the API key, Apply.
  2. Once it runs:  docker exec -it llm-stack strata-setup
  3. Test it, then:  bash $0 --cleanup   (removes the old llama.cpp and Strata test folders)
EOF
