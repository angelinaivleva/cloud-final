#!/usr/bin/env python3
"""Print one random password that satisfies the variant policy:
>= 15 characters (we use 28), upper, lower, digit and at least one symbol.
Symbols are limited to URL/shell/XML-safe ones so the value can go into a
DSN (CLICKHOUSE_URL), a single-quoted SQL literal and ClickHouse XML unchanged.
"""

import secrets
import string

SYMBOLS = "-_.!*~"
ALPHABET = string.ascii_letters + string.digits + SYMBOLS


def generate(length: int = 28) -> str:
    while True:
        pw = "".join(secrets.choice(ALPHABET) for _ in range(length))
        if (
            any(c.islower() for c in pw)
            and any(c.isupper() for c in pw)
            and any(c.isdigit() for c in pw)
            and sum(c in SYMBOLS for c in pw) >= 2
        ):
            return pw


if __name__ == "__main__":
    print(generate())
