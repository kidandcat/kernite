KERNC ?= ../../build/kern
CC ?= clang
CFLAGS ?= -std=c99 -O3 -march=native -Wall -Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition -pedantic -Werror
C11FLAGS ?= -std=c11 -O3 -march=native -Wall -Wextra -Werror
OUT_DIR ?= ../../build/bench/100m-rows
GEN_C := $(OUT_DIR)/k100m_rows.c
KN_BIN := $(OUT_DIR)/k100m_rows
C_BIN := $(OUT_DIR)/c_100m_rows
GEN_BIN := $(OUT_DIR)/gen_rows

.PHONY: all check fmt verify bench clean

all: $(KN_BIN) $(C_BIN) $(GEN_BIN)

$(OUT_DIR):
	mkdir -p $(OUT_DIR)

$(GEN_C): k100m_rows.kn | $(OUT_DIR)
	$(KERNC) build --emit-c k100m_rows.kn -o $(GEN_C)

$(KN_BIN): $(GEN_C)
	$(CC) $(CFLAGS) $(GEN_C) -o $(KN_BIN) -lpthread

$(C_BIN): c_100m_rows.c | $(OUT_DIR)
	$(CC) $(C11FLAGS) -flto c_100m_rows.c -o $(C_BIN) -pthread

$(GEN_BIN): gen_rows.c | $(OUT_DIR)
	$(CC) $(C11FLAGS) gen_rows.c -o $(GEN_BIN) -pthread -lm

check:
	$(KERNC) check -Werror k100m_rows.kn
	$(KERNC) fmt --check k100m_rows.kn

fmt:
	$(KERNC) fmt -w k100m_rows.kn

verify: all
	@set -eu; \
	DATA="$(OUT_DIR)/verify_1m.txt"; \
	OUT_KN="$(OUT_DIR)/verify_kn.out"; \
	OUT_C="$(OUT_DIR)/verify_c.out"; \
	trap 'rm -f "$$DATA" "$$OUT_KN" "$$OUT_C"' EXIT; \
	$(GEN_BIN) 1000000 "$$DATA"; \
	$(KN_BIN) "$$DATA" > "$$OUT_KN"; \
	$(C_BIN) "$$DATA" 8 > "$$OUT_C"; \
	diff -u "$$OUT_C" "$$OUT_KN"; \
	echo "OK: 1M-row exact diff parity (k100m_rows == c_100m_rows)"

bench: all
	python3 run_bench.py "$(OUT_DIR)" "$(GEN_BIN)" "$(KN_BIN)" "$(C_BIN)"

clean:
	rm -rf $(OUT_DIR)
