# Qwen4-35B-A3B on a single RTX 5090

[![License: MIT](https://img.shields.io/badge/License-MIT-blue)](LICENSE) [![Engine: NInfer](https://img.shields.io/badge/Engine-NInfer-000000)](https://github.com/Neroued/ninfer) [![Model: Hugging Face](https://img.shields.io/badge/Model-Hugging%20Face-FFD21E)](https://huggingface.co/neroued/Qwen4-35B-A3B-NInfer)

This is the setup I use to run Qwen4-35B-A3B locally on one RTX 5090, shared in case it is
useful to you. It gives you a private chat API on your own machine that most AI coding tools
can talk to.

Everything runs in Docker, so you are not installing a compiler or CUDA on your machine.

## Speed

Measured with the `Makefile` as it is in this repo: the Q8 n-gram table, an 8 GiB host context
cache and `memory=48GB` for WSL (see below). One request in December 2026 on my RTX 5090, a
10,342-token prompt:

| What | Result |
|---|---|
| Reading the prompt | ~36,500 tok/s, first token after 544 ms |
| Generating | 443.6 tok/s, over only 74 tokens |

That is a single short answer, not a benchmark, so treat 443.6 tok/s as a rough sense of speed
and not a typical figure. The server was ready about 3 minutes 45 seconds after `make serve`.

An earlier, longer measurement used a different setup: the built-in n-gram table, an older
NInfer revision and a 2 GiB host context cache. It was one real coding session with
[pi](https://pi.dev), 14 requests one at a time, thinking on (`xhigh`), 13 tools, prompts
growing from 9K to 58K tokens:

| What | Result |
|---|---|
| Generating, per request (14 requests) | 79–118 tok/s, median ~106 |
| Reading a fresh ~9K-token prompt | ~4,200 tok/s, first token after 2.4 s |
| Follow-up turns (68–99.8% of the prompt already cached) | first token after 0.1–0.6 s |
| Draft tokens accepted by speculative decoding | ~31% (23–45% per request) |

I saw no clear slowdown as that conversation grew to about 58K tokens. The two measurements are
not comparable: different setup, and a 74-token answer is far shorter than a long coding
session. I have not measured whether the Q8 table changes speed. The numbers come from the
server's own `req#N done` log lines (`make serve` keeps them in `logs/serve.log`, which is not
part of this repository). Parallel requests, other tasks and other prompts will give different
numbers.

## What you need

- **An RTX 5090.** This is the one hard requirement — the engine is compiled for that chip only
  and will not build on anything else.
- **~61 GB of free disk** — ~32 GiB for the model, ~20.3 GiB for the Q8 n-gram table, ~5 GB
  for the Docker image.
- **Docker** — [Docker Desktop](https://docs.docker.com/desktop/install/windows-install/) on
  Windows, or [Docker Engine](https://docs.docker.com/engine/install/) plus the
  [NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html)
  on Linux.
- **On Windows, [Git for Windows](https://git-scm.com/download/win)** — it provides `git` and
  `make`. Run the commands below in its Git Bash terminal, not PowerShell.
- A current [NVIDIA driver](https://www.nvidia.com/download/index.aspx).

**Host RAM matters here.** The Q8 n-gram table (~20.3 GiB) lives in system RAM
(`--ple-placement host`), and NInfer pins more host RAM for conversation context: 8 GiB here
(`--host-cache-capacity 8GiB`). Its startup check wants the table, that cache, about 6 GiB of
other host memory by the end of loading (calculated from the runs) and an 8 GiB reserve to be
free. On Windows, Docker Desktop runs inside WSL2 and WSL2 caps itself at 50% of your Windows
RAM by default, which is about 31 GiB on a 64 GB machine. That is not enough.

How much you need, for the table plus the 8 GiB cache:

- `memory=40GB` fails. Measured: `make serve` stops with "PLE Host RAM budget is insufficient".
- About `memory=45GB` is the least that should work. That is calculated from the measurements,
  not tested, and leaves no margin.
- `memory=48GB` works. Measured: the server was ready, docker stats showed 32.59 GiB used of
  47.04 GiB, 13.1 GiB was still available inside WSL and swap was not used. Windows still had
  10.8 GiB free of 63.4 GiB.

With a 2 GiB host cache instead, `memory=40GB` starts (measured), with about 1 GiB to spare
(calculated). That is the trade if 48GB is too much for your machine; the cache setting is in the
`Makefile`.

I recommend this in `%UserProfile%\.wslconfig`:

```ini
[wsl2]
memory=48GB
swap=32GB
```

That leaves about 16 GiB for Windows on a 64 GB machine. Do not set `memory=` below the
default: `memory=24GB`, for example, would lower the cap rather than raise it. `swap=32GB` is
disk-backed and independent of `memory=`, so keep it as it is. For other RAM sizes, use the
figures above rather than a percentage: about 45GB at least for the 8 GiB cache (calculated),
and each GiB less of host cache lowers that by about 1 GiB (also calculated).

`memory=` is a limit, not a reservation. WSL takes memory from Windows as the server needs it,
and I measured about 36 GiB used by the VM while serving. While the server runs, the memory it
pins is not given back. When you stop it with `make stop` or Ctrl+C, that memory is freed at
once inside WSL, and WSL's default `autoMemoryReclaim=dropCache` returns the page cache (the
model file it read) to Windows. In a run with `memory=40GB`, the
WSL VM went from 26.7 GiB right after stopping to 2.7 GiB about 5 minutes later. You do not
need to change any setting for this.

To apply it, quit Docker Desktop and run `wsl --shutdown` in PowerShell. That stops every WSL
distro and every running container. WSL also restarts on its own about 8 seconds after all
distro shells close.

## Running it

This wrapper is not published on GitHub yet, so there is nothing to clone. Run these commands
from the folder that holds this `Makefile`:

```bash
make setup   # downloads the ~32 GiB model and the ~20.3 GiB Q8 n-gram table — slow, but you only do it once
make build   # builds the Docker image
make serve   # starts the server
```

`make setup` can be interrupted and re-run; it picks up where it left off. A file that is
already there is not re-hashed, so a re-run is quick, and an existing model file is not
downloaded again. `make verify` does the full checksum check of both files. A download that fails
its checksum is deleted and fetched afresh on the next run. `make serve` refuses to start if
either file is missing.

`make serve` creates the `ninfer-net` Docker network on first run, so there is nothing to set
up by hand.

`make serve` needs a terminal that stays open. Started in the background, detached or with its
input redirected, it stops at once and says that stdin closed. Press Ctrl+C to stop it — the
container shuts down with it. If Ctrl+C does not stop it, run `make stop` from a second
terminal; that always works, and it also clears a container that was left behind.

## Checking it works

With the server running, in another terminal:

```bash
curl http://127.0.0.1:8080/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{
    "model": "qwen4-35b-a3b-nvfp4",
    "messages": [{"role": "user", "content": "Say hello in one sentence."}]
  }'
```

A reply means you are up.

## Using it

The server speaks the same API as OpenAI, so most tools that let you set a custom API
endpoint will work. Point them at `http://127.0.0.1:8080/v1`, use the model name
`qwen4-35b-a3b-nvfp4`, and put anything you like as the API key. The key is not checked unless
you start the server with `NINFER_API_KEY` set:

```bash
make serve NINFER_API_KEY=your-secret-here
```

Clients then have to send that value as their API key. Choose your own secret; never commit it.

By default the server is published on `127.0.0.1` only, so only your own machine can reach it.

### Reaching it from another machine

To let other machines on your network connect, opt in explicitly, and give it a key:

```bash
make serve BIND_ADDR=0.0.0.0 NINFER_API_KEY=your-secret-here
```

Without `NINFER_API_KEY`, `make serve` refuses to start when `BIND_ADDR` is anything other than
`127.0.0.1`.

For [pi](https://pi.dev), a package sets this up for you:

```bash
pi install npm:pi-localllm-provider
```

Then run `/localllm` inside pi, choose **＋ Add server**, and give it
`http://127.0.0.1:8080/v1`. It works out the rest on its own. After that you can start pi
directly on this model:

```bash
pi --model qwen4-35b-a3b-nvfp4
```

## Why it is fast

What is configured in the `Makefile`:

- **A 4-bit model (NVFP4).** The expert layers are stored as 4-bit NVFP4 and the other
  projections as 8-bit FP8, as the model file's recipe describes
  (`ninfer/docs/weight-conversion.md`). Smaller numbers mean less memory traffic, which is what
  limits speed here.
- **A compressed memory cache (fp8).** The conversation history is stored at reduced precision
  (`--kv-dtype fp8`), leaving room for very long chats — a 262,144-token context. The linear
  state is kept at full fp32 precision (`--linear-state-dtype fp32`).
- **Speculative decoding (DFlash2).** The model drafts 7 tokens ahead
  (`--spec dflash2 --draft-tokens 7`) using the full proposal head (`--proposal-head full`) to
  propose them, and the main model checks them in one pass. Easy guesses get accepted,
  surprising ones do not.
- **The n-gram embedding table in host RAM.** `--ple-placement host` keeps that large table out
  of GPU memory, leaving the VRAM for the model and the cache.
- **A Q8 n-gram table.** `--ngram-table` loads the 8-bit table from the model repository in
  place of the one built into the model file, which is smaller but stored at lower precision.
  The model card reports under 0.1% perplexity difference and says most users can keep the
  built-in table. Averages like that can hide differences on rare tokens, so I use Q8 anyway. The cost
  is a ~20.3 GiB download and ~20.3 GiB of host RAM, roughly double the built-in table's
  ~10.7 GiB. To go back, delete the `--ngram-table` line and the `test -f "$(NGRAM)"` line from
  the `serve` target in the `Makefile`; you can then also remove the `NGRAM` lines from `model`
  and `verify` so they stop fetching and checking the Q8 file. The memory figures above then
  drop by roughly 10 GiB (my estimate, not measured).
- **An 8 GiB host context cache.** Host context holds conversations evicted from the GPU's
  context space, so they can be restored without recomputing. `--host-cache-capacity 8GiB` is
  about NInfer's default (plus snapshot space). `--media-cache-capacity 0` means a resent
  image is preprocessed again; I chose that to save RAM. To restore its default, remove that
  flag; it has no `default` keyword. To save RAM on the host cache instead, lower
  `--host-cache-capacity`; 2GiB works with `memory=40GB`, at the cost that long chats evicted
  under parallel load are re-prefilled.

To change any of it, edit the `serve` target in the `Makefile`. Sampling follows NInfer's Qwen4
preset, since no sampling flags are set; the alternatives are commented at the bottom of the
`Makefile`. Two limits to know if you change it: `--top-k` must be 20 or less, and the engine
only accepts a repetition penalty of 1 (none). The per-flag table is in
`ninfer/docs/startup-configuration.md`, and `ninfer/docs/serving.md` covers the server.

## Credit and licence

The hard part is [NInfer](https://github.com/Neroued/ninfer) by Neroued (Apache-2.0), a C++/CUDA
engine built for this GPU. This repository is only a Makefile around it. The model weights come
from the [Hugging Face model card](https://huggingface.co/neroued/Qwen4-35B-A3B-NInfer) and
carry their own licence. My wrapper is MIT — see [LICENSE](LICENSE).
