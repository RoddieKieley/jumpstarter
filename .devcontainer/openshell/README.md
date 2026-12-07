# jumpstarter devcontainer for OpenShell sandboxes

This directory holds the OpenShell variant of the repository's dev container.
The default `uv` configuration stays at `../devcontainer.json` + `../Containerfile`;
this variant lives in its own subdirectory so both exist side by side.

## Is this the documented way to have multiple configs?

Yes. The Development Container Specification defines three valid locations for
`devcontainer.json`:

1. `.devcontainer/devcontainer.json`
2. `.devcontainer.json`
3. `.devcontainer/<folder>/devcontainer.json` — exactly one level deep

and explicitly says that several may exist at once, with the implementing tool
providing a way to choose. So `.devcontainer/openshell/devcontainer.json` is the
standard "named variant" layout. The `Containerfile` name is arbitrary: the
spec only requires `build.dockerfile` to point at it (relative to
`devcontainer.json`), and `build.context` to be relative as well.

Selection:

- **VS Code**: when more than one configuration is present, *Dev Containers:
  Reopen in Container* offers them as a picker (it discovers
  `.devcontainer/*/devcontainer.json`).
- **Dev Container CLI**: select explicitly with
  `devcontainer up --config .devcontainer/openshell/devcontainer.json`.
- **OpenShell**: it has no devcontainer support; build the image first and pass
  the resulting reference to `openshell sandbox create --from`.

## What is different from the `uv` variant

| Concern | `uv` variant | This variant |
| --- | --- | --- |
| Base | `mcr.microsoft.com/devcontainers/base:bookworm` | `debian:bookworm-slim` |
| Image `USER` | root (base default); `remoteUser: vscode` | `sandbox` (UID 1000, primary GID 1000, supplementary group 0) |
| `WORKDIR` | `/opt` | `/sandbox` |
| `HOME` | the base image's root-owned default | `/sandbox` (set by the sandbox runtime) |
| Repository | `/opt` | `/sandbox/src/<git-host>/<org>/<repo>` (this project: `/sandbox/src/github.com/jumpstarter-dev/jumpstarter`) |
| Caches | `$HOME` | `/tmp/jumpstarter` (ephemeral; the workspace PVC is 8Gi in the current dev gateway) |
| Toolchain | Python/uv only | Go 1.26.3, Python 3.14.8 + uv, Rust stable, docs, controller tools, envtest |
| Lifecycle | `make sync`, `pre-commit install` on create/start | no lifecycle commands; `jumpstarter-warm` seeds caches instead |
| Devices | binds `/dev/bus/usb` | none (OpenShell has no device passthrough) |
| Ports | client forwards | `openshell forward` / `--expose`, loopback only |

Why: OpenShell runs the image with one unprivileged identity, no capabilities,
`no-new-privileges`, `network=none`, and a Landlock policy that makes only the
workspace and `/tmp` writable. It replaces the image entrypoint with its trusted
`sandbox` runtime. A stock devcontainer image therefore fails or loses its
tooling. The full requirement analysis is kept as a local workspace artifact
(outside this repository) rather than committed documentation.

## Build

Dev Container CLI (adds the `devcontainer.metadata` label and applies features):

```sh
devcontainer build \
  --workspace-folder . \
  --config .devcontainer/openshell/devcontainer.json \
  --image-name ghcr.io/jumpstarter-dev/jumpstarter-devcontainer:dev
```

Podman (the OpenShell gateway on this workstation uses the Podman driver):

```sh
podman build \
  -f .devcontainer/openshell/Containerfile \
  -t localhost/jumpstarter-openshell:dev .
```

Build arguments: `GO_VERSION`, `PYTHON_VERSION`, `PREWARM` (default `1`; set
`0` for a smaller image that fetches caches on first use), `ENVTEST_K8S_VERSION`.

For an arm64 gateway, build with `--platform linux/arm64` (or a manifest list).

## Run as an OpenShell sandbox

The gateway must be able to see the image: build with the gateway's own engine
(Podman here) or push it to a registry.

```sh
openshell sandbox create \
  --name js-dev \
  --from localhost/jumpstarter-openshell:dev \
  --cpu 4 --memory 8Gi \
  --policy .devcontainer/openshell/sandbox-policy.yaml \
  --upload .:/sandbox/src/github.com/jumpstarter-dev/jumpstarter
```

`--upload` copies the repository to
`/sandbox/src/github.com/jumpstarter-dev/jumpstarter` and respects `.gitignore`
(so `controller/bin/`, `.venv`, and test data stay out). `--upload` cannot be
combined with a trailing command; the sandbox opens a login shell.

Then seed the writable caches once per workspace:

```sh
openshell sandbox exec -n js-dev --no-login-shell -- jumpstarter-warm
```

OpenShell replaces the container environment at launch: only `PATH` and `HOME`
survive, and it sets `HOME=/sandbox`. That is why the image does not rely on
cache environment variables: `/etc/profile.d/10-jumpstarter.sh` restores them
for login shells, and `jumpstarter-warm` seeds `/tmp/jumpstarter/{uv,go,cargo}`
plus the versioned tools. Caches live in `/tmp` because the Kubernetes
workspace PVC is 8Gi in the current dev gateway, which a full toolchain cache
would fill. Set
`JUMPSTARTER_CACHE_DIR` to relocate them (for example to a larger volume).
Re-running `jumpstarter-warm` after a pod restart is cheap (~5 s) because the
image carries the read-only source caches.

Typical smoke tests:

```sh
openshell sandbox exec -n js-dev -- bash -lc 'cd /sandbox/src/github.com/jumpstarter-dev/jumpstarter && go version && uv --version && rustc --version'
openshell sandbox exec -n js-dev -- bash -lc 'cd /sandbox/src/github.com/jumpstarter-dev/jumpstarter && make -C controller build'
openshell sandbox exec -n js-dev -- bash -lc 'cd /sandbox/src/github.com/jumpstarter-dev/jumpstarter && make -C python lint'
```

Notes:

- `jumpstarter-warm` copies the versioned controller tools and envtest assets
  into `$LOCALBIN` (`/sandbox/.local/bin`), which the Makefiles use because the
  image exports `LOCALBIN`. Without it, Make will re-download them (the policy
  allows the Go proxy) and write into the workspace.
- `uv sync` / `make sync` writes `python/.venv` inside the workspace; the
  pre-warmed uv cache makes it fast and offline-capable.
- The Rust toolchain lives in `/opt` with the real `rustc`/`cargo` binaries
  symlinked into `/usr/local/bin`, because OpenShell drops `RUSTUP_HOME` at
  launch; cargo uses `CARGO_HOME=/tmp/jumpstarter/cargo`.
- The policy permits PyPI, the Go proxy + checksum DB, crates.io, and GitHub
  over TLS, plus a **development-only** `test_fetches` block for `quay.io`,
  `kojipkgs.fedoraproject.org`, and GitHub release assets used by the test
  suites. It is a development convenience, not a least-privilege statement;
  tighten it (use `protocol: rest` with `access: read-only` where possible,
  remove unused hosts, pin binaries) before sharing the sandbox, and drop
  `test_fetches` outside development.
- Secrets must go through providers, not `--env`. Nothing secret is baked into
  the image.

## What still has to run on the host

These need privileges, devices, or a container runtime that the sandbox does
not provide:

- `make -C controller deploy-*`, `make test-operator-e2e-ci`, kind clusters
- `podman build` / `docker build` of jumpstarter images
- USB-device and other hardware exporter tests (`/dev/bus/usb`)
- `make -C controller protobuf-gen` (it shells out to a `buf` container)
- anything requiring `sudo`, systemd, `CAP_SYS_ADMIN`, or `/dev/kvm`
- UDP-based driver tests (`tftp`, `snmp`) while the sandbox's `sendto`/`sendmsg`
  interception returns `EDESTADDRREQ`; run them on the host

For a dev server inside the sandbox, bind loopback and forward explicitly:

```sh
openshell sandbox exec -n js-dev -- bash -lc 'cd /sandbox/src/github.com/jumpstarter-dev/jumpstarter && python3 -m http.server 8000 --bind 127.0.0.1' &
openshell forward start 8000 js-dev
```

## Known gateway limitations

Validated on an OpenShell gateway running OpenShell `0.1.11-rhaiv.0`. The image
builds, pulls, starts, applies the policy, and runs the toolchains. Two runtime
behaviours still shape the workflow:

- The sandbox denies even a no-op `setuid(getuid())`/`setgid(getgid())`. GNU
  make spawns recipe programs with `posix_spawn` and `POSIX_SPAWN_RESETIDS`, so
  without a workaround every recipe fails with `make: <program>: Operation not
  permitted`. This image installs `/usr/local/lib/openshell-noresetids.so` and
  a `/usr/local/bin/make` wrapper that clears the flag; `make` works as
  shipped. Remove both when the runtime allows a no-op id reset. A caller that
  invokes `/usr/bin/make` directly bypasses the wrapper (recursive make from
  the wrapper inherits the preload).
- Long `sandbox exec` streams can be reset (`h2 protocol error ...
  INTERNAL_ERROR`). Run long commands detached with `setsid` and poll, or
  retry; this is a gateway issue to report upstream.

## VS Code

- With `openshell sandbox create --editor vscode`, VS Code connects over
  **Remote-SSH** — the `devcontainer.json` is not applied in that mode.
- To use the dev container metadata on a host, run *Dev Containers: Reopen in
  Container* and pick this configuration, or use the CLI command above.
- The extension list and settings are kept in sync with the `uv` variant, with
  Go and Rust extensions added and the shell set to `bash`.
