KERNC ?= ../../build/kernc
CC ?= clang
CFLAGS ?= -std=c99 -O3 -march=native -Wall -Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition -pedantic -Werror
OUT ?= ../../build/kgrep
GEN_C ?= ../../build/kgrep.c

.PHONY: all check fmt clean

all: $(OUT)

$(GEN_C): kgrep.kn search.kn gitignore.kn sys.kn
	$(KERNC) build kgrep.kn -o $(GEN_C)

$(OUT): $(GEN_C) kgrep_sys.c
	$(CC) $(CFLAGS) $(GEN_C) kgrep_sys.c -o $(OUT) -lpthread

check:
	$(KERNC) check kgrep.kn
	$(KERNC) fmt --check sys.kn gitignore.kn search.kn kgrep.kn

fmt:
	$(KERNC) fmt -w sys.kn gitignore.kn search.kn kgrep.kn

clean:
	rm -f $(OUT) $(GEN_C)
