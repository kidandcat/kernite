KERNC ?= ../../build/kern
CC ?= clang
CFLAGS ?= -std=c99 -O3 -march=native -Wall -Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition -pedantic -Werror
OUT_DIR ?= ../../build/bench/vt
DATA_DIR := $(OUT_DIR)/data
GEN_C := $(OUT_DIR)/kvt.c
BIN := $(OUT_DIR)/kvt

.PHONY: all check fmt verify bench clean

all: $(BIN)

$(OUT_DIR):
	mkdir -p $(OUT_DIR)

$(GEN_C): kvt.kn | $(OUT_DIR)
	$(KERNC) build --emit-c kvt.kn -o $(GEN_C)

$(BIN): $(GEN_C)
	$(CC) $(CFLAGS) $(GEN_C) -o $(BIN) -lm

check:
	$(KERNC) check -Werror kvt.kn
	$(KERNC) fmt --check kvt.kn

fmt:
	$(KERNC) fmt -w kvt.kn

verify: $(BIN)
	@set -eu; \
	python3 gen_payloads.py "$(DATA_DIR)"; \
	D1="$$($(BIN) --dump "$(DATA_DIR)/mixed_real.vt")"; \
	D2="$$($(BIN) --dump "$(DATA_DIR)/mixed_real.vt")"; \
	test -n "$$D1"; \
	test "$$D1" = "$$D2"; \
	$(BIN) --bench "$(DATA_DIR)/ascii_plain.vt" 1 3; \
	echo "OK: VT payloads generated, deterministic --dump verified"

bench: $(BIN)
	@set -eu; \
	python3 gen_payloads.py "$(DATA_DIR)"; \
	for f in ascii_plain.vt utf8_dense.vt sgr_heavy.vt csi_cursor_scroll.vt mixed_real.vt; do \
		printf "%-22s " "$$f"; \
		$(BIN) --bench "$(DATA_DIR)/$$f" 3 11; \
	done

clean:
	rm -rf $(OUT_DIR)
