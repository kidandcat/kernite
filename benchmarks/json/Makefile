KERNC ?= ../../build/kern
CC ?= clang
CFLAGS ?= -std=c99 -O3 -march=native -Wall -Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition -pedantic -Werror
OUT_DIR ?= ../../build/bench/json
DATA_DIR := $(OUT_DIR)/data
GEN_C := $(OUT_DIR)/kjson.c
BIN := $(OUT_DIR)/kjson

.PHONY: all check fmt verify bench clean

all: $(BIN)

$(OUT_DIR):
	mkdir -p $(OUT_DIR)

$(GEN_C): kjson.kn | $(OUT_DIR)
	$(KERNC) build --emit-c kjson.kn -o $(GEN_C)

$(BIN): $(GEN_C)
	$(CC) $(CFLAGS) $(GEN_C) -o $(BIN) -lm

check:
	$(KERNC) check -Werror kjson.kn
	$(KERNC) fmt --check kjson.kn

fmt:
	$(KERNC) fmt -w kjson.kn

verify: $(BIN)
	@set -eu; \
	mkdir -p "$(DATA_DIR)"; \
	python3 gen_json.py --size-kb 128 --out "$(DATA_DIR)/verify_128k.json"; \
	python3 gen_json.py --check-parity "$(DATA_DIR)/verify_128k.json" "$(BIN)"; \
	rm -f "$(DATA_DIR)/verify_128k.json"

bench: $(BIN)
	@set -eu; \
	mkdir -p "$(DATA_DIR)"; \
	python3 gen_json.py --size-mb 10 --out "$(DATA_DIR)/synthetic_10mb.json"; \
	python3 gen_json.py --check-parity "$(DATA_DIR)/synthetic_10mb.json" "$(BIN)" 5 15

clean:
	rm -rf $(OUT_DIR)
