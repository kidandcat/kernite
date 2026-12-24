KERNC ?= ../../build/kern
CC ?= clang
CFLAGS ?= -std=c99 -O3 -march=native -Wall -Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition -pedantic -Werror
OUT_DIR ?= ../../build/bench/deflate
DATA_DIR := $(OUT_DIR)/data
GEN_C := $(OUT_DIR)/kdeflate.c
BIN := $(OUT_DIR)/kdeflate

.PHONY: all check fmt verify bench clean

all: $(BIN)

$(OUT_DIR):
	mkdir -p $(OUT_DIR)

$(GEN_C): kdeflate.kn | $(OUT_DIR)
	$(KERNC) build --emit-c kdeflate.kn -o $(GEN_C)

$(BIN): $(GEN_C)
	$(CC) $(CFLAGS) $(GEN_C) -o $(BIN) -lm

$(DATA_DIR)/std_concat.txt: | $(OUT_DIR)
	mkdir -p $(DATA_DIR)
	cat ../../std/*.kn > $(DATA_DIR)/std_concat.txt
	cp ../../bootstrap/kernc.c $(DATA_DIR)/kernc_c.txt
	python3 -c 'import random; rng = random.Random(42); out = bytearray(); target = 2097152; \
(lambda: [out.extend((out[off:off+16] if (len(out) > 1024 and (i & 3) == 0) else bytes([i & 255, (i * 7) & 255, (i >> 3) & 255, 0]))) for i in range(target // 4) for off in [rng.randrange(0, max(1, len(out) - 16))]])(); \
open("$(DATA_DIR)/structured_bin.bin", "wb").write(out[:target])'

check:
	$(KERNC) check -Werror kdeflate.kn
	$(KERNC) fmt --check kdeflate.kn

fmt:
	$(KERNC) fmt -w kdeflate.kn

verify: $(BIN) $(DATA_DIR)/std_concat.txt
	@set -eu; \
	SRC="$(DATA_DIR)/std_concat.txt"; \
	for lvl in 6 12; do \
		COMP="$(OUT_DIR)/std.L$${lvl}.def"; \
		DEC="$(OUT_DIR)/std.L$${lvl}.out"; \
		ZDEC="$(OUT_DIR)/std.L$${lvl}.zout"; \
		$(BIN) --comp-dump "$$SRC" "$$lvl" "$$COMP"; \
		$(BIN) --decomp-dump "$$COMP" "$$(wc -c < "$$SRC" | tr -d ' ')" "$$DEC"; \
		cmp "$$SRC" "$$DEC"; \
		python3 -c 'import sys, zlib; d = open(sys.argv[1], "rb").read(); open(sys.argv[2], "wb").write(zlib.decompress(d, -15))' "$$COMP" "$$ZDEC"; \
		cmp "$$SRC" "$$ZDEC"; \
		rm -f "$$COMP" "$$DEC" "$$ZDEC"; \
		echo "OK: deflate L$${lvl} round-trip + zlib(-15) cross-check exact"; \
	done

bench: $(BIN) $(DATA_DIR)/std_concat.txt
	@set -eu; \
	for name in kernc_c.txt std_concat.txt structured_bin.bin; do \
		SRC="$(DATA_DIR)/$$name"; \
		SZ="$$(wc -c < "$$SRC" | tr -d ' ')"; \
		COMP="$(OUT_DIR)/$${name}.L6.def"; \
		printf "=== %s (%s B) ===\n" "$$name" "$$SZ"; \
		$(BIN) --comp-dump "$$SRC" 6 "$$COMP"; \
		$(BIN) --decomp-bench "$$COMP" "$$SZ" 3 15; \
		$(BIN) --comp-bench "$$SRC" 6 2 7; \
		$(BIN) --comp-bench "$$SRC" 12 1 3; \
		rm -f "$$COMP"; \
	done

clean:
	rm -rf $(OUT_DIR)
