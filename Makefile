# versioned name: upstream reuses the same file name across revisions, so each revision gets its own local file
MODEL := models/qwen4_35b_a3b.v3-9d2d7d0.ninfer
CONTAINER := ninfer-serve
NETWORK := ninfer-net
# host-side publish address; anything but loopback requires NINFER_API_KEY
BIND_ADDR ?= 127.0.0.1

NINFER_REPO := https://github.com/Neroued/ninfer.git
# first documented ninfer revision with --ngram-table
NINFER_REF := 06013e643f84b02ed73b3b01a21ff26dfb3aa224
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
# Q8 n-gram table; absent at MODEL_REV, so it has its own revision pin
NGRAM := models/qwen4_35b_a3b.ngram-q8.c2c71ee.ninfer
NGRAM_FILE := qwen4_35b_a3b.ngram-q8.ninfer
NGRAM_REV := c2c71ee14785204f649d88cf44e292bbbc1ed898
NGRAM_URL := https://huggingface.co/$(MODEL_REPO)/resolve/$(NGRAM_REV)/$(NGRAM_FILE)
NGRAM_SHA256 := 46c9db85cbe3f15b381b880f2442470248b9c57f8ae8e737903db635622276ac
NGRAM_SIZE := 21846065152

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
	@test -f "$(NGRAM)" || { echo "Missing $(NGRAM) - download it first."; exit 1; }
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
		--ngram-table /$(NGRAM) \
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
		--memory-headroom 1GiB \
		--host-cache-capacity 8GiB \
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

# $(1) local file, $(2) url, $(3) pinned byte size, $(4) sha256, $(5) size label
define fetch
if test -f "$(1)" && [ "$$(wc -c < "$(1)")" -eq $(3) ]; then \
	echo "$(1) already present; run make verify to re-check its checksum."; \
else \
	part=0; \
	test -f "$(1).part" && part=$$(wc -c < "$(1).part"); \
	if [ "$$part" -lt $(3) ]; then \
		echo "Downloading $(notdir $(2)) (~$(5), resumable)..."; \
		curl -L --fail --retry 3 -C - -o "$(1).part" "$(2)" || exit 1; \
	fi; \
	if echo "$(4)  $(1).part" | sha256sum --check --status; then \
		mv "$(1).part" "$(1)" && echo "Downloaded and verified $(1)."; \
	else \
		rm -f "$(1).part"; \
		echo "Checksum mismatch; removed $(1).part, the next run downloads afresh."; \
		exit 1; \
	fi; \
fi
endef

# $(1) local file, $(2) sha256; a subshell so its exit does not end the recipe
define check
( test -f "$(1)" || { echo "Missing $(1) - run make model."; exit 1; }; \
if echo "$(2)  $(1)" | sha256sum --check --status; then \
	echo "$(1) checksum OK."; \
else \
	echo "$(1) checksum MISMATCH (expected $(2))."; \
	exit 1; \
fi )
endef

model:
	@mkdir -p models
	@$(call fetch,$(MODEL),$(MODEL_URL),$(MODEL_SIZE),$(MODEL_SHA256),32 GiB)
	@$(call fetch,$(NGRAM),$(NGRAM_URL),$(NGRAM_SIZE),$(NGRAM_SHA256),20.3 GiB)

verify:
	@rc=0; \
	$(call check,$(MODEL),$(MODEL_SHA256)) || rc=1; \
	$(call check,$(NGRAM),$(NGRAM_SHA256)) || rc=1; \
	exit $$rc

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
