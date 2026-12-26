
 &copy; Matteo Corti, ETH Zurich, 2009-2012

 &copy; Matteo Corti, 2009-2026

  see AUTHORS for the complete list of contributors

![](https://img.shields.io/github/v/release/matteocorti/check_rbl@)&nbsp;![](https://img.shields.io/github/downloads/matteocorti/check_rbl/latest/total)&nbsp;![](https://img.shields.io/github/downloads/matteocorti/check_rbl/total)&nbsp;![](https://img.shields.io/github/license/matteocorti/check_rbl)&nbsp;![](https://img.shields.io/github/stars/matteocorti/check_rbl)&nbsp;![](https://img.shields.io/github/forks/matteocorti/check_rbl)

# check\_rbl

A Nagios plugin to check if an SMTP server is blacklisted

## IPv4 and IPv6 targets

With `-H`, check_rbl uses the first IPv4 address by default. If the DNS
lookup succeeds without an A record, it tries AAAA and uses the first
IPv6 address. Each run checks one address. To check both families on a
dual-stack host, run two checks.

```sh
check_rbl -H mail.example.org -4 -s zen.spamhaus.org
check_rbl -H mail.example.org -6 -s zen.spamhaus.org
```

Use `-4` (`--ipv4`) or `-6` (`--ipv6`) to restrict the target family.
Combining them, supplying a conflicting literal address, or failing to
resolve the requested family returns UNKNOWN. DNS errors and timeouts
do not trigger AAAA fallback.

`--force-ipv4-resolver` controls DNS transport independently of the target.
For IPv6 targets the plugin reverses all 32 hexadecimal digits and queries
the RBL for A records. URL checks with `-U` skip target address resolution.

## Authoritative DNS queries

By default, check_rbl uses the system resolver or the resolver selected
with `-n`. Some RBLs return `127.255.255.254` when they reject a query
through a public resolver. Enable the optional fallback to retry only
affected zones directly.

```sh
check_rbl -H mail.example.org -s zen.spamhaus.org --authoritative-fallback
check_rbl -H mail.example.org -s zen.spamhaus.org -A
```

Use `-A` (`--authoritative`) to query each RBL directly from the start.
It takes precedence over fallback and cannot be combined with `-n`.
Fallback can use `-n` for the initial query and NS discovery. The block
code is checked before return code filters, which apply to the final answer.

Both modes use recursive DNS to resolve the host and discover nameserver
addresses. Direct queries require outbound DNS access. Failed discovery,
an invalid direct response or another block returns UNKNOWN. An authoritative
NXDOMAIN means the entry is absent. Allow enough time with `-t` for the
additional DNS lookups.

## Known bugs and problems

Needs ```Data::Validate::Domain``` 0.12 to handle fully qualified host names with an ending dot (e.g., "example.org.")

## Example

```
check_rbl -H example.org -t 60 -c 1 -w 1 -s cbl.abuseat.org -s spamsources.fabel.dk -s mail-abuse.blacklist.jippg.org -s korea.services.net -s psbl.surriel.com -s dyna.spamrats.com -s noptr.spamrats.com -s spam.spamrats.com -s bl.spamcop.net -s pbl.spamhaus.org -s sbl.spamhaus.org -s xbl.spamhaus.org -s db.wpbl.info -s dnsbl.kempt.net -s rbl.schulte.org -s sbl-xbl.spamhaus.org -s zen.spamhaus.org -s dnsbl.dronebl.org -s dnsbl.spfbl.net -s z.mailspike.net
```

### Filter DNS return codes

To count only selected A records, quote the server argument in the shell.

```sh
check_rbl -H example.org -s 'bl.mailspike.net=127.0.0.[10;11;12]'
```

For multiple zones, put one entry per line in `plugins.ini` and run
`check_rbl -H example.org --extra-opts=rbl@/etc/plugins.ini`.

```ini
[rbl]
server=bl.mailspike.net=127.0.0.[10;11;12]
server=hostkarma.junkemailfilter.com=127.0.0.2
```

A zone counts once if any A record matches. Repeated filters for the same
zone are combined. Replace any unfiltered entry for that zone, since a bare
zone accepts every A record. Invalid filters return UNKNOWN.

### See also

[Comparison of DNS blacklists](https://en.wikipedia.org/wiki/Comparison_of_DNS_blacklists) on Wikipedia for a list.

## Bugs
Please report any bugs or feature requests through the
web interface at [https://github.com/matteocorti/check_rbl/issues](https://github.com/matteocorti/check_rbl/issues)
