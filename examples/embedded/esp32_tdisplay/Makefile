KERNC ?= ../../../build/kern
PORT ?= /dev/cu.usbserial-58AF0013131

.PHONY: check fmt gen build flash monitor clean

check:
	$(KERNC) check tdisplay_ui.kn
	$(KERNC) fmt --check tdisplay_ui.kn

fmt:
	$(KERNC) fmt -w tdisplay_ui.kn

gen:
	mkdir -p build
	$(KERNC) build --emit-c tdisplay_ui.kn -o build/tdisplay_ui_kn.c

build:
	idf.py build

flash:
	idf.py -p $(PORT) flash

monitor:
	idf.py -p $(PORT) monitor

clean:
	idf.py fullclean
