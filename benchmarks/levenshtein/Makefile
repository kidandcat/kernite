KERNC ?= ../../build/kern
CC ?= clang
CFLAGS ?= -std=c99 -O3 -Wall -Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition -pedantic -Werror
OUT ?= ../../build/levenshtein
GEN_C ?= ../../build/levenshtein.c

.PHONY: all check fmt run verify clean

all: $(OUT)

$(GEN_C): levenshtein.kn
	$(KERNC) build --emit-c levenshtein.kn -o $(GEN_C)

$(OUT): $(GEN_C)
	$(CC) $(CFLAGS) $(GEN_C) -o $(OUT)

check:
	$(KERNC) check levenshtein.kn
	$(KERNC) fmt --check levenshtein.kn

fmt:
	$(KERNC) fmt -w levenshtein.kn

run: $(OUT)
	$(OUT) $$(cat input.txt)

verify: $(OUT)
	@out=$$($(OUT) $$(cat input.txt)); \
	expected=$$(printf "times: 7656\nmin_distance: 7"); \
	if [ "$$out" != "$$expected" ]; then \
		echo "MISMATCH:"; echo "$$out"; exit 1; \
	fi; \
	echo "OK: times: 7656 / min_distance: 7"

clean:
	rm -f $(OUT) $(GEN_C)
