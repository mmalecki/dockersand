# The launcher finds its other files relative to itself, so everything goes
# under one prefix, in the same layout as the checkout.
PREFIX ?= /usr/local

.PHONY: all install uninstall

# Nothing to build
all:

install:
	install -d "$(DESTDIR)$(PREFIX)/bin" "$(DESTDIR)$(PREFIX)/libexec/dockersand/hooks" \
		"$(DESTDIR)$(PREFIX)/share/dockersand/dockerfiles" "$(DESTDIR)$(PREFIX)/share/dockersand/egress-proxy"
	install -m 755 bin/dockersand "$(DESTDIR)$(PREFIX)/bin/dockersand"
	install -m 755 libexec/dockersand/hooks/* "$(DESTDIR)$(PREFIX)/libexec/dockersand/hooks"
	for file in dockerfiles/* egress-proxy/*; do \
		if [ -x "$$file" ]; then mode=755; else mode=644; fi; \
		install -m "$$mode" "$$file" "$(DESTDIR)$(PREFIX)/share/dockersand/$$file" || exit 1; \
	done

uninstall:
	rm -f "$(DESTDIR)$(PREFIX)/bin/dockersand"
	rm -rf "$(DESTDIR)$(PREFIX)/libexec/dockersand" "$(DESTDIR)$(PREFIX)/share/dockersand"
