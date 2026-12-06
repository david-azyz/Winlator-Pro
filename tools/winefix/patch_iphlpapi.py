#!/usr/bin/env python3
"""Robustness fix for Wine's iphlpapi GetAdaptersAddresses.

On Android (and under Box64) the kernel does not expose every per-family
network table that Wine asks the nsiproxy driver for: /proc/net entries are
blocked by SELinux and some netlink queries return nothing. Upstream Wine
then treats a missing table for ONE address family as a hard error and
aborts the whole call, and the failure path dereferences a half-built
adapter list and crashes the calling process.

Windows itself never fails GetAdaptersAddresses for this - it simply lists
the addresses it can read. This patch makes Wine behave the same way:
  1. call_families(): a missing IPv4 or IPv6 table is skipped, not fatal
     (only an out-of-memory condition still aborts).
  2. adapters_addresses_alloc(): when there are zero interfaces, return
     ERROR_NO_DATA cleanly instead of walking an empty allocation.

This affects any program that enumerates network adapters (very common for
license checks that identify the machine by its MAC address), not one
particular application. It does not disable or bypass anything.
"""
import sys
p = sys.argv[1]; s = open(p).read()

old1 = """    DWORD err;

    if (family != AF_INET)
    {
        err = fn( aa, AF_INET6, flags );
        if (err) return err;
    }

    if (family != AF_INET6)
    {
        err = fn( aa, AF_INET, flags );
        if (err) return err;
    }
    return err;
}"""
new1 = """    DWORD err = ERROR_SUCCESS;

    if (family != AF_INET)
    {
        err = fn( aa, AF_INET6, flags );
        if (err == ERROR_NOT_ENOUGH_MEMORY) return err;
        if (err) WARN( "IPv6 table not available (%lu), skipped\\n", err );
    }

    if (family != AF_INET6)
    {
        err = fn( aa, AF_INET, flags );
        if (err == ERROR_NOT_ENOUGH_MEMORY) return err;
        if (err) WARN( "IPv4 table not available (%lu), skipped\\n", err );
    }
    return ERROR_SUCCESS;
}"""
assert old1 in s, "call_families block not found (Wine version mismatch?)"
s = s.replace(old1, new1)

old2 = """                                  (void **)&stat, sizeof(*stat), count, 0 );
    if (err) return err;

    needed = *count"""
new2 = """                                  (void **)&stat, sizeof(*stat), count, 0 );
    if (err) return err;

    if (!*count)
    {
        NsiFreeTable( luids, rw, dyn, stat );
        return ERROR_NO_DATA;
    }

    needed = *count"""
assert old2 in s, "adapters_addresses_alloc block not found (Wine version mismatch?)"
s = s.replace(old2, new2)

open(p, "w").write(s)
print("iphlpapi_main.c patched (network enumeration robustness)")
