# llm-stack: llama-swap in front of Strata and llama.cpp, in ONE container (no Docker socket needed).
#
# Two variants, chosen with the build argument CUDA_VARIANT and published as two tags:
#   cuda12  Pascal (GTX 10, Quadro P), Volta, Turing, Ampere, Ada (Strata's CUDA 12 engine: sm_60 to sm_89)
#   cuda13  Turing (RTX 20) and newer; required for RTX 50 / RTX PRO Blackwell (sm_120)
#
# Every upstream version is pinned below. Renovate (renovate.json) opens a pull request when one changes.

ARG CUDA_VARIANT=cuda12

# renovate: datasource=docker depName=ghcr.io/niko1221/strata versioning=regex:^(?<major>\d+)\.(?<minor>\d+)\.(?<patch>\d+)(\.(?<build>\d+))?-cuda12$
ARG STRATA_TAG_CUDA12=0.2.29-cuda12
# renovate: datasource=docker depName=ghcr.io/niko1221/strata versioning=regex:^(?<major>\d+)\.(?<minor>\d+)\.(?<patch>\d+)(\.(?<build>\d+))?-cuda13$
ARG STRATA_TAG_CUDA13=0.2.29-cuda13
# renovate: datasource=docker depName=ghcr.io/ggml-org/llama.cpp versioning=regex:^server-cuda12-b(?<major>\d+)$
ARG LLAMA_CPP_TAG_CUDA12=server-cuda12-b13186
# renovate: datasource=docker depName=ghcr.io/ggml-org/llama.cpp versioning=regex:^server-cuda13-b(?<major>\d+)$
ARG LLAMA_CPP_TAG_CUDA13=server-cuda13-b13186
# renovate: datasource=github-releases depName=mostlygeek/llama-swap
ARG LLAMA_SWAP_VERSION=v281

# ---- upstream images for each variant (BuildKit only pulls the ones the chosen variant uses) ------------------------------
FROM ghcr.io/niko1221/strata:${STRATA_TAG_CUDA12} AS strata-cuda12
FROM ghcr.io/niko1221/strata:${STRATA_TAG_CUDA13} AS strata-cuda13
FROM ghcr.io/ggml-org/llama.cpp:${LLAMA_CPP_TAG_CUDA12} AS llama-src-cuda12
FROM ghcr.io/ggml-org/llama.cpp:${LLAMA_CPP_TAG_CUDA13} AS llama-src-cuda13

# ---- llama.cpp: take llama-server, its ggml libraries and the NVIDIA libraries they link to ------------------------------
# Every library that llama-server or a ggml library links to from the CUDA toolkit or NVIDIA's packages (CUDA runtime,
# cuBLAS, NCCL, ...) is copied. The GPU driver's own libraries (libcuda, libnvidia-*) are left out: they come from the host.
FROM llama-src-${CUDA_VARIANT} AS llama
RUN set -e; mkdir -p /out/cuda; \
    for f in /app/llama-server /app/*.so; do ldd "$f" || true; done \
      | awk '/=> \// {print $3}' \
      | grep -E '/lib(cudart|cublas|cublasLt|nccl|nvrtc|nvrtc-builtins|nvJitLink|cufft|curand|cusparse|cusolver)\.so' \
      | sort -u \
      | while read -r lib; do cp -L "$lib" /out/cuda/; done; \
    ls -l /out/cuda; \
    test -n "$(ls /out/cuda)"

# ---- llama-swap: release binary, checked against the release's published checksums ---------------------------------------
FROM ubuntu:24.04 AS swap
ARG LLAMA_SWAP_VERSION
RUN set -e; apt-get update; apt-get install -y --no-install-recommends ca-certificates curl; \
    v="${LLAMA_SWAP_VERSION#v}"; \
    base="https://github.com/mostlygeek/llama-swap/releases/download/${LLAMA_SWAP_VERSION}"; \
    cd /tmp; \
    curl -fsSLO "$base/llama-swap_${v}_linux_amd64.tar.gz"; \
    curl -fsSLO "$base/llama-swap_${v}_checksums.txt"; \
    grep " llama-swap_${v}_linux_amd64.tar.gz\$" "llama-swap_${v}_checksums.txt" | sha256sum -c -; \
    mkdir -p /out; tar -xzf "llama-swap_${v}_linux_amd64.tar.gz" -C /out llama-swap; \
    /out/llama-swap --version

# ---- final image ------------------------------------------------------------------------------------------------------------
FROM strata-${CUDA_VARIANT}
ARG CUDA_VARIANT
ARG STRATA_TAG_CUDA12
ARG STRATA_TAG_CUDA13
ARG LLAMA_CPP_TAG_CUDA12
ARG LLAMA_CPP_TAG_CUDA13
ARG LLAMA_SWAP_VERSION

COPY --from=llama /app/ /opt/llama/
COPY --from=llama /out/cuda/ /opt/llama/cuda/
COPY --from=swap /out/llama-swap /usr/local/bin/llama-swap
COPY rootfs/ /
COPY config/llama-swap.yaml /opt/llm-stack/llama-swap.default.yaml

# Fail the build if llama-server or a ggml backend cannot find a library (the GPU driver's libcuda comes from the host).
RUN set -e; chmod 0755 /usr/local/bin/llm-stack-entrypoint /usr/local/bin/strata-setup /usr/local/bin/llm-stack-health /usr/local/bin/llm-stack-model; \
    miss=$(for f in /opt/llama/llama-server /opt/llama/*.so; do \
             LD_LIBRARY_PATH=/opt/llama:/opt/llama/cuda ldd "$f" 2>/dev/null | grep 'not found' | grep -vE 'libcuda\.so|libnvidia' | sed "s|^|$(basename "$f"): |"; \
           done | sort -u); \
    if [ -n "$miss" ]; then echo "MISSING LIBRARIES:"; echo "$miss"; exit 1; fi; \
    if [ "$CUDA_VARIANT" = cuda13 ]; then s="$STRATA_TAG_CUDA13"; l="$LLAMA_CPP_TAG_CUDA13"; else s="$STRATA_TAG_CUDA12"; l="$LLAMA_CPP_TAG_CUDA12"; fi; \
    printf 'variant=%s\nstrata=%s\nllama.cpp=%s\nllama-swap=%s\n' "$CUDA_VARIANT" "$s" "$l" "$LLAMA_SWAP_VERSION" > /opt/llm-stack/versions; \
    du -sxm /opt /root /tmp /var/tmp 2>/dev/null | awk '{s+=$1} END {print s+0}' > /opt/llm-stack/baseline-mb

# Strata keeps its engines in STRATA_COMPONENTS_DIR. The base image puts them in /opt/strata/components, inside the container,
# so an engine Strata downloads later (the Qwen4 engine) would be lost with every new container and `strata serve` (which
# never downloads) would fail. The entrypoint seeds /data/components from the image and points Strata there.
# The base image already keeps HOME, XDG_STATE_HOME, XDG_CONFIG_HOME and STRATA_INSTALL_DIR under /data. TMPDIR is moved
# there too: downloads are staged in the temp folder, and /tmp would be inside docker.img.
# Nothing big is written inside the container; check with: docker ps -s --filter name=llm-stack
ENV STRATA_COMPONENTS_DIR=/data/components \
    TMPDIR=/data/tmp \
    LLM_STACK_CONFIG=/config/llama-swap.yaml \
    LLM_STACK_PORT=8080 \
    LLM_THREADS=auto \
    LLM_MOE_CACHE_MIB=auto

LABEL org.opencontainers.image.title="llm-stack" \
      org.opencontainers.image.description="llama-swap + Strata + llama.cpp in one container (cuda12: Pascal to Ada; cuda13: RTX 20 and newer)" \
      org.opencontainers.image.source="https://github.com/bstottle/unraid-templates"

EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=8s --start-period=60s --retries=3 CMD ["/usr/local/bin/llm-stack-health"]
STOPSIGNAL SIGTERM
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/llm-stack-entrypoint"]
