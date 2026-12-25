# OpenCode Mobile

The opencode coding-agent experience, rebuilt as a native **iOS / iPadOS** app — with a real Linux shell baked in.

Because iPhone/iPad have no terminal, the app embeds **iSH-ARM64** (an ARM64 Linux userspace emulator,
[OpenMinis/ish-arm64](https://github.com/OpenMinis/ish-arm64), GPL-3.0) together with an Alpine Linux
aarch64 rootfs. The AI agent runs its tools inside that Linux sandbox: `bash`, `apk add`, `git`, `python3`,
compilers — anything the Alpine userland provides.

## What's in the box

| Area | What it does |
|---|---|
| `Engine/AgentEngine.swift` | The agent loop: stream LLM → tool calls → permission → execute in iSH → feed results back → repeat |
| `Engine/LLM.swift` | Streaming clients for **OpenAI-compatible** endpoints (DeepSeek / Kimi / GLM / OpenAI…) and **Anthropic** |
| `Engine/Tools.swift` | `bash`, `read_file`, `write_file`, `edit_file`, `list_dir`, `grep`, `glob`, `webfetch` |
| `iSH/OCMShellKernel.m` | Boots the iSH kernel, mounts the fakefs rootfs, spawns piped processes, hosts a PTY console |
| `UI/ChatView.swift` | Chat transcript with tool cards, streaming, inline approval cards, stop/abort |
| `UI/TerminalView.swift` | A real interactive `/bin/sh` on an iSH PTY |
| `UI/FileBrowserView.swift` | Browse the Alpine rootfs |
| `UI/SettingsView.swift` | Providers, API keys, model, permission mode (ask / auto / read-only), iterations, timeouts |

## Build (cloud, no Mac needed)

`.github/workflows/build-ios.yml` does everything on a `macos-15` GitHub runner:

1. clones `OpenMinis/ish-arm64` (branch `feature-arm64`) + submodules
2. builds `libish.a`, `libish_emu.a`, `libfakefs.a` for iOS arm64 (meson + ninja)
3. builds `fakefsify` and converts the Alpine aarch64 minirootfs into a fakefs rootfs
4. `xcodegen generate` → `xcodebuild build` (unsigned) → zips `Payload/OpenCode.app` into `OpenCode.ipa`
5. uploads the IPA as the `OpenCode-IPA` artifact

`deps/build_ish.sh`, `deps/build_aot.sh`, `deps/prepare_alpine_rootfs.sh` come from
[OpenMinis](https://github.com/OpenMinis/OpenMinis) (GPL-3.0) — the same toolchain that powers Minis' own
embedded shell. `iSH/OCMShellKernel.m` is a stripped-down adaptation of their `ISHKernel` / `ISHShellExecutor`.

## Install

The IPA is unsigned. Sign it with your own Apple ID using AltStore / SideStore / StikJIT / 爱思助手.
Free-account signatures last 7 days.

## Notes / limits

- First launch copies the bundled Alpine rootfs (~6 MB compressed) into Application Support, then boots iSH.
- iSH is a user-mode emulator: CPU-bound work is much slower than native. Compilers work, just be patient.
- The iSH build uses the AOT-only runtime (`-Djit=true -Djit_emit=false`), so **no JIT entitlement** is needed
  and the app works when sideloaded.
- `apk add` needs network access (the guest uses the host's network stack).
