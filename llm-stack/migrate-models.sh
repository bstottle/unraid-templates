#!/bin/bash
# Run on the Unraid host (not in a container). Two steps, each asks before it changes anything it cannot undo.
#
#   bash migrate-models.sh            set up /mnt/cache/appdata/llm-stack and put the model files there
#   bash migrate-models.sh --cleanup  after llm-stack works: delete the old test containers' folders
#
# The model files are HARD-LINKED out of the Hugging Face cache when possible: instant, no extra disk space, and they stay
# when the old cache folder is deleted later. If a hard link is not possible (another file system) they are copied.
set -euo pipefail

NEW=/mnt/cache/appdata/llm-stack
OLD_LLAMA=/mnt/cache/appdata/llama/models
OLD_STRATA=/mnt/cache/appdata/strata
UNSLOTH_CACHE="$OLD_LLAMA/models--unsloth--Qwen4-35B-A3B-GGUF"
GGML_CACHE="$OLD_LLAMA/models--ggml-org--Qwen4-35B-A3B-GGUF"      # the Q4_K_M file used before MTP: no longer needed
OLD_MTP="$OLD_LLAMA/mtp/mtp-Qwen4-35B-A3B-Q8_0.gguf"

# SHA-256 of the files (the Hugging Face blob names of the files you downloaded; the MTP file's is the one Strata pins)
SHA_SHARD1=df7f699db92f4950ec820c89925eb40d912ea6a4c3f0388610b37ffe8a9421e6
SHA_SHARD2=419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4
SHA_MTP=397b01d27efe1fc0f3f53bafb33f9d4f065cb1c22d7e4b5d042823e03b571f89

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

if [ "${1:-}" = "--cleanup" ]; then
  say "Old folders that llm-stack no longer uses"
  du -sh "$OLD_LLAMA/.." "$OLD_STRATA" 2>/dev/null || true
  echo "Stop and remove the old test containers first:  docker rm -f qwen4-test strata-test"
  for c in qwen4-test strata-test; do
    if docker ps -a --format '{{.Names}}' | grep -qx "$c"; then echo "Container $c still exists; remove it first."; exit 1; fi
  done
  echo "The model files in $NEW/models are hard links or copies, so they stay."
  ask "Permanently delete $OLD_LLAMA/.. (old llama.cpp appdata, including its Hugging Face cache)?" && rm -rf -- "${OLD_LLAMA%/models}"
  ask "Permanently delete $OLD_STRATA (old Strata test data)?" && rm -rf -- "$OLD_STRATA"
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
  verify "$NEW/models/qwen4-35b-a3b/MTP/mtp-Qwen4-35B-A3B-Q8_0.gguf" "$SHA_MTP"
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
