You can now filter DNS return codes for each RBL with `--server` or in `plugins.ini` (#1). For example, `--server 'bl.mailspike.net=127.0.0.[10;11;12]'` counts the zone only when at least one answer matches.

Use `-A` for direct authoritative RBL queries or `--authoritative-fallback` to retry only zones returning `127.255.255.254` (#46). Fallback is disabled by default.

Hostnames without an A record now fall back to AAAA. Use `-4` or `-6` to select a single address family (#65).

Removed `access.redhawk.org` from the sample configuration.
