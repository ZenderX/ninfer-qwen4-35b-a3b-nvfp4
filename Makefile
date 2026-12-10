# versioned name: upstream reuses the same file name across revisions, so each revision gets its own local file
MODEL := models/qwen4_35b_a3b.v3-9d2d7d0.ninfer
CONTAINER := ninfer-serve
NETWORK := ninfer-net
# host-side publish address; anything but loopback requires NINFER_API_KEY
BIND_ADDR ?= 127.0.0.1

NINFER_REPO := https://github.com/Neroued/ninfer.git
# ninfer revision the model card measured
NINFER_REF := 2e805846161afe47f7eb5a3739f72d3c310d829b
# must follow NINFER_REF so a command-line NINFER_REF override also changes the tag
IMAGE := ninfer:$(shell printf '%.8s' '$(NINFER_REF)')
MODEL_REPO := neroued/Qwen4-35B-A3B-NInfer
MODEL_FILE := qwen4_35b_a3b.ninfer
# pins the revision matching MODEL_SHA256
MODEL_REV := 9d2d7d030a6266a15daec5eb447374420c244a95
MODEL_URL := https://huggingface.co/$(MODEL_REPO)/resolve/$(MODEL_REV)/$(MODEL_FILE)
MODEL_SHA256 := e9a56be3a40a0976a3cb1a6fe9d9bffcd8da44afcf72d96daeed51f5e1854d85
# byte size of the pinned revision (X-Linked-Size); lets model skip hashing
MODEL_SIZE := 34205682944

.PHONY: build serve stop setup clone model verify

setup: clone model
	@echo "Setup complete. Next step: make build"

build:
	docker build --tag $(IMAGE) ninfer

serve:
# same make-time test as the --env/--api-key emission below, so the guard and the flags cannot disagree
	@if [ "$(BIND_ADDR)" != 127.0.0.1 ] && [ -z "$(if $(NINFER_API_KEY),set)" ]; then \
		echo "BIND_ADDR=$(BIND_ADDR) exposes the server beyond loopback; set NINFER_API_KEY first."; \
		exit 1; \
	fi
	@test -f "$(MODEL)" || { echo "Missing $(MODEL) - download it first."; exit 1; }
	@mkdir -p logs
	@docker rm --force $(CONTAINER) >/dev/null 2>&1 || true
	@docker network inspect $(NETWORK) >/dev/null 2>&1 || docker network create $(NETWORK)
# host trap is only a fallback (native Windows make may kill this shell first); closed stdin also stops the container
	trap 'docker rm --force $(CONTAINER) >/dev/null 2>&1; echo "Stopped $(CONTAINER)."' EXIT; \
	trap 'exit 130' INT TERM; \
	MSYS_NO_PATHCONV=1 docker run --rm \
		--name $(CONTAINER) \
		--network $(NETWORK) \
		--init \
		--env TINI_KILL_PROCESS_GROUP=1 \
		$(if $(NINFER_API_KEY),--env NINFER_API_KEY) \
		--interactive \
		--gpus '"device=0"' \
		--publish $(BIND_ADDR):8080:8080 \
		--volume "$(CURDIR)/models:/models:ro" \
		--volume "$(CURDIR)/logs:/logs" \
		$(IMAGE) \
		bash -c 'set -o pipefail; trap : INT TERM; exec 3<&0; \
			{ ninfer-serve "$$@" $(if $(NINFER_API_KEY),--api-key "$$NINFER_API_KEY") 2>&1 | tee -a /logs/serve.log; } & \
			cat <&3 >/dev/null 3<&- & wd=$$!; exec 3<&-; \
			wait -n -p done; st=$$?; \
				if [ "$$done" = "$$wd" ]; then st=143; echo "stdin closed, stopping the server: make serve needs a terminal kept open" >&2; fi; \
			kill 0 2>/dev/null; wait; exit $$st' _ \
		/$(MODEL) \
		--model-id qwen4-35b-a3b-nvfp4 \
		--host 0.0.0.0 \
		--max-context 262144 \
		--context-capacity auto \
		--max-concurrency 8 \
		--max-pending-requests 64 \
		--thinking-budget 40960 \
		--pending-timeout 2147483647 \
		--kv-dtype fp8 \
		--linear-state-dtype fp32 \
		--ple-placement host \
		--memory-headroom 512MiB \
		--host-cache-capacity 2GiB \
		--prefill-chunk 4096 \
		--cuda-graph \
		--spec dflash2 --draft-tokens 7 --proposal-head full \
		--preserve-thinking \
		--vision \
		--vision-memory-budget 1GiB \
		--media-cache-capacity 0

stop:
	@if docker ps --all --format '{{.Names}}' | grep -qx '$(CONTAINER)'; then \
		docker rm --force $(CONTAINER) >/dev/null && echo "Stopped $(CONTAINER)."; \
	else \
		echo "$(CONTAINER) is not running."; \
	fi

clone:
	@test -d ninfer/.git || git clone -c core.autocrlf=false $(NINFER_REPO) ninfer
	@git -C ninfer cat-file -e $(NINFER_REF)^{commit} 2>/dev/null || git -C ninfer fetch --quiet origin
	@git -C ninfer checkout --quiet --detach $(NINFER_REF)
	@echo "ninfer at $(NINFER_REF)."

model:
	@mkdir -p models
	@if test -f "$(MODEL)" && [ "$$(wc -c < "$(MODEL)")" -eq $(MODEL_SIZE) ]; then \
		echo "$(MODEL) already present; run make verify to re-check its checksum."; \
	else \
		part=0; \
		test -f "$(MODEL).part" && part=$$(wc -c < "$(MODEL).part"); \
		if [ "$$part" -lt $(MODEL_SIZE) ]; then \
			echo "Downloading $(MODEL_FILE) (~32 GiB, resumable)..."; \
			curl -L --fail --retry 3 -C - -o "$(MODEL).part" "$(MODEL_URL)" || exit 1; \
		fi; \
		if echo "$(MODEL_SHA256)  $(MODEL).part" | sha256sum --check --status; then \
			mv "$(MODEL).part" "$(MODEL)" && echo "Downloaded and verified $(MODEL)."; \
		else \
			rm -f "$(MODEL).part"; \
			echo "Checksum mismatch; removed $(MODEL).part, the next run downloads afresh."; \
			exit 1; \
		fi; \
	fi

verify:
	@test -f "$(MODEL)" || { echo "Missing $(MODEL) - run make model."; exit 1; }
	@if echo "$(MODEL_SHA256)  $(MODEL)" | sha256sum --check --status; then \
		echo "$(MODEL) checksum OK."; \
	else \
		echo "$(MODEL) checksum MISMATCH (expected $(MODEL_SHA256))."; \
		exit 1; \
	fi

# Sampling flags are omitted above: Qwen4-35B-A3B applies its own preset
# (ninfer docs/cli.md preset table, docs/serving.md).
# To override, add the flags to the serve command.
#
# 1. Qwen4 thinking preset (default when thinking is on)
# --temperature 1.0 \
# --top-p 0.95 \
# --top-k 20 \
# --min-p 0 \
# --presence-penalty 0 \
#
# 2. Qwen4 non-thinking preset (applied automatically when thinking is disabled)
# --temperature 0.7 \
# --top-p 0.80 \
# --top-k 20 \
# --min-p 0 \
# --presence-penalty 1.5 \
