KERNC ?= ../../build/kern
CC ?= clang
CFLAGS ?= -std=c99 -O3 -march=native -Wall -Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition -pedantic -Werror
OUT ?= ../../build/kgrep
GEN_C ?= ../../build/kgrep.c

.PHONY: all check fmt verify clean

all: $(OUT)

$(GEN_C): kgrep.kn search.kn gitignore.kn sys.kn
	$(KERNC) build --emit-c kgrep.kn -o $(GEN_C)

$(OUT): $(GEN_C) kgrep_sys.c
	$(CC) $(CFLAGS) $(GEN_C) kgrep_sys.c -o $(OUT) -lpthread

check:
	$(KERNC) check -Werror kgrep.kn
	$(KERNC) fmt --check sys.kn gitignore.kn search.kn kgrep.kn

fmt:
	$(KERNC) fmt -w sys.kn gitignore.kn search.kn kgrep.kn

verify: $(OUT)
	@set -eu; \
	TMP_A="../../build/kgrep_verify_a.out"; \
	TMP_B="../../build/kgrep_verify_b.out"; \
	trap 'rm -f "$$TMP_A" "$$TMP_B"' EXIT; \
	for args in \
		'-c return' \
		'-c KN_TRAP' \
		'-c -i error|warn|fail' \
		'-n return|struct|import'; do \
		$(OUT) $$args ../../selfhost ../../std | sort > "$$TMP_A"; \
		test -s "$$TMP_A"; \
		if command -v rg >/dev/null 2>&1; then \
			rg --no-heading $$args ../../selfhost ../../std | sort > "$$TMP_B"; \
			diff -u "$$TMP_B" "$$TMP_A"; \
		fi; \
	done; \
	echo "OK: kgrep verified across selfhost/ + std/ (parity with rg when installed)"

clean:
	rm -f $(OUT) $(GEN_C)
