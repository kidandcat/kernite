KERNC ?= ../../../build/kern

.PHONY: check fmt build uf2 flash clean

check:
	$(KERNC) check rp2040_app.kn
	$(KERNC) fmt --check rp2040_app.kn

fmt:
	$(KERNC) fmt -w rp2040_app.kn

build:
	pio run

uf2: build
	mkdir -p build
	cp .pio/build/pico/firmware.uf2 build/kernite_rp2040.uf2
	@echo "UF2 ready: build/kernite_rp2040.uf2"

flash: build
	pio run -t upload

clean:
	rm -rf .pio build
