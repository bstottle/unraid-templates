# llm-stack

One Unraid container that serves local LLMs through **llama-swap**, with two engines inside it:

| Model name | Engine | Measured on a Quadro P5000 (Qwen4-35B-A3B UD-Q4_K_XL, code prompt) |
|---|---|---|
| `qwen4-strata` (alias `qwen4`) | Strata + MTP drafter | ~66 tok/s writing, ~627 tok/s reading |
| `qwen4-llamacpp` | llama.cpp + MTP (depth 2) + expert cache | ~46 tok/s writing, ~610 tok/s reading |

llama-swap starts the engine a request names, stops the other one (one GPU, one model at a time), and unloads after 30 idle
minutes. Its web UI (`/ui`) shows what is loaded and has an unload button. Open WebUI, scripts and notebooks use the
OpenAI-compatible API at `/v1` with the API key. No Docker socket is mounted: llama-swap only starts processes inside this
container.

## Images

| Tag | For | Strata engine | llama.cpp |
|---|---|---|---|
| `bstottle42/llm-stack:cuda12` | Pascal (GTX 10, Quadro P) up to Ada (RTX 40) | CUDA 12.9 engine, sm_60 to sm_89 | CUDA 12.8 build |
| `bstottle42/llm-stack:cuda13` | RTX 20 and newer; **required** for RTX 50 / RTX PRO Blackwell | CUDA 13 engine (Strata's standard) | CUDA 13 build |

Unraid templates cannot look at the GPU, so the tag is chosen in the template's **Repository** field (default `:cuda12`).
On an RTX 20/30/40 either works; `:cuda13` is the path Strata tests most. Driver: 575+ for `:cuda12`, 580+ for `:cuda13`.

## Settings per machine

The template's defaults are safe anywhere: no CPU pinning, and llama.cpp's threads and expert cache detected at start
(`auto`: physical cores the container may use; GPU memory minus 8 GiB). Strata sizes itself to the card. Tuned values:

| Setting (template field) | SuperTower: Quadro P5000 16 GB, 2 × E5-2660 v4 | 4070 box: RTX 4070 12 GB, E5-2630 v4 |
|---|---|---|
| Repository | `bstottle42/llm-stack:cuda12` | `bstottle42/llm-stack:cuda13` (or `:cuda12`) |
| CPU pinning / CPUset | cores 14-27 (socket 1, where the GPU is) | none (one socket) |
| Extra Parameters: add | `--cpuset-mems=1` | nothing |
| llama.cpp threads | `14` (auto gives the same when pinned) | `auto` (10) |
| llama.cpp expert cache (MiB) | `8192` (tested; auto gives the same) | `auto` (4096); raise while VRAM stays under ~11.5 GB |
| Allowed host names | `SuperTower` (+ Tailscale name) | that server's name |

Pinning matters only on dual-socket machines: find the GPU's socket with
`cat /sys/bus/pci/devices/0000:<bus>/numa_node` (bus from `nvidia-smi`) and its cores with `lscpu | grep "NUMA node"`.
On a 64 GB machine, a model start loads ~36 GB into RAM; leave room for Unraid and other containers.

## Layout on the server

```
/mnt/cache/appdata/llm-stack/
├── models/qwen4-35b-a3b/
│   ├── UD-Q4_K_XL/Qwen4-35B-A3B-UD-Q4_K_XL-0000{1,2}-of-00002.gguf   (mounted read/write at /models)
│   └── MTP/mtp-Qwen4-35B-A3B-Q8_0.gguf                                (llama.cpp's draft layer)
├── strata/    (/data: Strata's prepared files, its own MTP drafter, engines, presets, logs)
└── config/    (/config: llama-swap.yaml)
```

Everything is on the cache pool path (`/mnt/cache/...`): `/mnt/user` goes through Unraid's FUSE layer, which is slower for 36 GB
model loads.

## First install

1. **Container:** Unraid has had no "Template Repositories" setting since 6.10, so copy the template onto the flash drive
   (Unraid terminal):

   ```sh
   wget -O /boot/config/plugins/dockerMan/templates-user/my-llm-stack.xml \
     https://raw.githubusercontent.com/bstottle/unraid-templates/main/llm-stack/llm-stack.xml
   ```

   Then Docker tab → **Add Container** → Template list → under **User templates**, pick **llm-stack**.
   Set the API key (`openssl rand -hex 24`), check the port (default 8089), Apply. It starts without any model: llama-swap
   answers, and a model only loads when a request asks for it. Image updates show on the Docker tab as usual; to pick up a
   changed template, run the same `wget` again and re-open the container's Edit page.
2. **Qwen4 model files** (SuperTower, already downloaded by the earlier test containers), on the Unraid host:

   ```sh
   wget -O /tmp/migrate-models.sh https://raw.githubusercontent.com/bstottle/unraid-templates/main/llm-stack/migrate-models.sh
   bash /tmp/migrate-models.sh
   ```

   It hard-links the files out of the old Hugging Face cache (instant, no extra space), offers a SHA-256 check, and offers to
   delete the old ggml-org Q4_K_M model. On a new machine, skip this: add models with `llm-stack-model` (below), and
   remove the `qwen4-*` entries from `/config/llama-swap.yaml` unless you also put the Qwen4 files in the layout above.
3. **Strata, once:** `docker exec -it llm-stack strata-setup`. This checks the model files once, builds Strata's MTP drafter
   (~0.9 GB download from Qwen's repo, once), installs the Qwen4 engine into `/data/components` and saves the preset `mtp`.
4. **Open WebUI:** add an OpenAI connection `http://<server-ip>:8089/v1` with the same key. Both models appear in its list.
5. **Old test containers and folders** (SuperTower), when everything works: `docker rm -f qwen4-test strata-test`, then
   `bash /tmp/migrate-models.sh --cleanup` (re-run the `wget` above if the server was rebooted: `/tmp` is in RAM).

## Finding, adding and removing models

`llm-stack-model` runs inside the container and does the looking-up for you:

```sh
docker exec llm-stack llm-stack-model search gemma 4                              # GGUF repos on Hugging Face
docker exec llm-stack llm-stack-model inspect unsloth/gemma-4-26B-A4B-it-GGUF     # what it holds, what fits here
docker exec -it llm-stack llm-stack-model add unsloth/gemma-4-26B-A4B-it-GGUF     # shows the plan, asks, downloads
docker exec llm-stack llm-stack-model list
docker exec llm-stack llm-stack-model remove gemma-4-26b-a4b -y
```

- **inspect** reads the repository's file list and the first megabytes of one model file (nothing else is downloaded) and
  shows: the model's design (dense or MoE, experts, trained context), extra files (MTP draft layer, vision projector),
  whether Strata can run it, this machine's GPU and RAM, and for every quant its download size, the VRAM and RAM it needs
  here, whether it fits, and which one it recommends. The estimates are weights + KV cache + ~1.5 GB working memory.
- **add REPO** takes the recommended quant (or `--quant Q5_K_M`), downloads it into `/models/NAME` (resumable, SHA-256
  checked) with the MTP layer if there is one, and adds a llama.cpp entry NAME to `llama-swap.yaml`: MoE models get the
  experts-in-RAM settings, dense models are fitted by llama.cpp. llama-swap reloads the config by itself. Options:
  `--name`, `--ctx N` (default 32768), `--vision` (images), `--strata` (also prepare it for Strata and add `NAME-strata`;
  only for Strata's own model families: Qwen4-35B-A3B, Qwen3.8-Flash-Next, Ling-3.2-Air, Inkling-2-Mini, Hy4-Flash),
  `--no-config`, `-y` (no question; needed without `-it`). Gated repositories: `docker exec -e HF_TOKEN=... -it ...`.
- **list** shows each model folder, its size and which entries use it.
- **remove NAME -y** deletes the entries `add` made (and the Strata preset) and the folder. It refuses while a hand-written
  entry or Strata's saved setup uses the folder (the Qwen4 folder, for example).

Entries made by `add` are marked with `# >>> llm-stack-model NAME` comments; edit their flags freely but keep the markers.
Every change is checked with `llama-swap --validate` before the file is saved. If something else shares the GPU, or the
estimates should assume less RAM, set the template's optional `LLM_VRAM_MIB` / `LLM_RAM_MIB`.

**ZFS:** if `appdata` is snapshotted or replicated (sanoid/syncoid), keep `models` on its own dataset without snapshots:
otherwise a removed model keeps its space until the snapshots expire, and every download is replicated.

## Why starts are fast

- llama-swap runs Strata with `strata serve --profile launch-mtp`: the saved setup, in the foreground. Unlike `strata launch`,
  it does not re-check the model files and never downloads anything. Only `strata-setup` does those, once.
- Strata's engines live in `/data/components`, not inside the container, so a new container or a new image does not download
  the Qwen4 engine again. The entrypoint copies the image's engines there once per image version.
- What a model start still costs is reading the weights into RAM and VRAM (about a minute), which no setting avoids.

## Keeping docker.img small

Everything that grows lives in appdata: model files (`/models`), Strata's engines, prepared files, drafter, state, home folder
and temp files (`/data`), and the config (`/config`). Inside the container only the image itself takes space. The container's
log is capped at 3 × 50 MB by the template's `--log-opt` settings.

Check it any time:

```bash
docker ps -s --filter name=llm-stack      # SIZE = written inside the container; should stay in the MB range
docker system df                          # images, containers and build cache in docker.img
```

The entrypoint also warns in the container log if more than 500 MB have been written inside the container. If you see that,
`docker exec llm-stack du -xh -d2 /opt /root /tmp | sort -h | tail` shows where.

After switching to llm-stack, the separate images from testing can go:
`docker image rm ghcr.io/ggml-org/llama.cpp:server-cuda`. Keep or remove the `ghcr.io/niko1221/strata` image as you like:
llm-stack is built on it, so identical layers are stored only once.

## Updates

Versions are pinned in `Dockerfile` (`STRATA_TAG_CUDA12/13`, `LLAMA_CPP_TAG_CUDA12/13`, `LLAMA_SWAP_VERSION`). Renovate opens
one pull request per project (the CUDA 12 and 13 pins move together); the workflow builds and smoke-tests both variants (no GPU
in CI: binaries, libraries, config, auth). Merging pushes `:cuda12` and `:cuda13`, plus a tag per variant naming all versions,
e.g. `cuda12-strata-0.2.28_llama-b13043_swap-v280`. Unraid shows "update ready"; to roll back, put the previous version tag in
the template's Repository field.

After a **Strata** update: if `qwen4-strata` fails to start, run `strata-setup` again, then re-run the code benchmark.

Pascal needs CUDA 12. If an upstream project stops publishing CUDA 12 builds, Renovate's pull request will fail the build and the
pinned versions keep working.

## Repository secrets

- `DOCKERHUB_USERNAME` and `DOCKERHUB_TOKEN`: a Docker Hub personal access token with Read & Write repository access
  (Cloud Sandboxes off).
- `RENOVATE_TOKEN`: a GitHub fine-grained personal access token for **this repository only**, with Contents, Pull requests,
  Issues and Workflows set to Read and write. Renovate runs self-hosted in `.github/workflows/renovate.yml` (daily, or Actions →
  renovate → Run workflow); no Renovate/Mend app is installed. Fine-grained tokens expire: note the date and renew it.
