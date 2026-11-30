# The launcher finds its other files relative to itself, so everything goes
# under one prefix, in the same layout as the checkout.
PREFIX ?= /usr/local

.PHONY: all install uninstall

# Nothing to build
all:

# After uninstall, so that a file no longer in the checkout doesn't stay
install: uninstall
	install -d "$(DESTDIR)$(PREFIX)/bin" "$(DESTDIR)$(PREFIX)/libexec/dockersand/hooks" \
		"$(DESTDIR)$(PREFIX)/share/dockersand/dockerfiles" "$(DESTDIR)$(PREFIX)/share/dockersand/egress-proxy"
	install -m 755 bin/dockersand "$(DESTDIR)$(PREFIX)/bin/dockersand"
	install -m 644 libexec/dockersand/agent.bash "$(DESTDIR)$(PREFIX)/libexec/dockersand"
	install -m 755 libexec/dockersand/hooks/* "$(DESTDIR)$(PREFIX)/libexec/dockersand/hooks"
	install -m 644 dockerfiles/* "$(DESTDIR)$(PREFIX)/share/dockersand/dockerfiles"
	install -m 644 egress-proxy/* "$(DESTDIR)$(PREFIX)/share/dockersand/egress-proxy"

uninstall:
	rm -f "$(DESTDIR)$(PREFIX)/bin/dockersand"
	rm -rf "$(DESTDIR)$(PREFIX)/libexec/dockersand" "$(DESTDIR)$(PREFIX)/share/dockersand"
