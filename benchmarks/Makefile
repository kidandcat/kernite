SUBDIRS := levenshtein 100m-rows deflate json vt

.PHONY: all check fmt verify clean

all:
	@for d in $(SUBDIRS); do $(MAKE) -C $$d all; done

check:
	@for d in $(SUBDIRS); do $(MAKE) -C $$d check; done
	$(MAKE) -C ../examples/kgrep check

fmt:
	@for d in $(SUBDIRS); do $(MAKE) -C $$d fmt; done
	$(MAKE) -C ../examples/kgrep fmt

verify:
	@for d in $(SUBDIRS); do echo "==> verify $$d"; $(MAKE) -C $$d verify; done
	@echo "==> verify examples/kgrep"
	$(MAKE) -C ../examples/kgrep verify

clean:
	@for d in $(SUBDIRS); do $(MAKE) -C $$d clean; done
