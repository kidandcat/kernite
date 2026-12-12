KERNC ?= ../../build/kernc
CC ?= clang
CFLAGS ?= -std=c99 -O2 -Wall -Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes -Wold-style-definition -pedantic -Werror
OBJCFLAGS ?= -fobjc-arc -O2
LDFLAGS ?= -framework Cocoa -framework QuartzCore -framework Metal -framework MetalKit

BUILD_DIR ?= ../../build
GEN_C := $(BUILD_DIR)/ui_demo_kn.c
SOKOL_OBJ := $(BUILD_DIR)/ui_demo_sokol.o
ADAPTER_OBJ := $(BUILD_DIR)/ui_demo_adapter.o
OUT := $(BUILD_DIR)/ui_demo

.PHONY: all run check fmt clean

all: $(OUT)

$(GEN_C): demo.kn ../../std/ui.kn ../../std/str.kn ../../std/result.kn
	$(KERNC) build demo.kn -o $(GEN_C)

$(SOKOL_OBJ): sokol_impl.m vendor/sokol_app.h vendor/sokol_gfx.h vendor/sokol_glue.h vendor/sokol_log.h
	$(CC) $(OBJCFLAGS) -c sokol_impl.m -o $(SOKOL_OBJ)

$(ADAPTER_OBJ): sokol_ui_adapter.c $(GEN_C)
	$(CC) $(CFLAGS) -I$(BUILD_DIR) -c sokol_ui_adapter.c -o $(ADAPTER_OBJ)

$(OUT): $(ADAPTER_OBJ) $(SOKOL_OBJ)
	$(CC) $(ADAPTER_OBJ) $(SOKOL_OBJ) $(LDFLAGS) -o $(OUT)

run: $(OUT)
	$(OUT)

check:
	$(KERNC) check demo.kn
	$(KERNC) fmt --check demo.kn

fmt:
	$(KERNC) fmt -w demo.kn

clean:
	rm -f $(GEN_C) $(SOKOL_OBJ) $(ADAPTER_OBJ) $(OUT)
