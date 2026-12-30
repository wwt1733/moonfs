"""Check the compiler itself. The moon build tool has a different version."""
import re
import subprocess


def supported(output):
    """Compare release candidates numerically, ignoring build metadata.

    >>> supported("v0.10.20+65efd5b93 (2026-11-05)")
    False
    >>> supported("v1.0.0-rc2+ca74ebe6d (2026-12-04)")
    False
    >>> supported("v1.0.0-rc3+59b6157b9 (2026-12-22)")
    True
    >>> all(map(supported, ["1.0.0-rc10", "v1.0.0", "1.0.1", "v2.0.0"]))
    True
    >>> any(map(supported, ["", "unknown", "v1.0.0-beta", "1.0.0-rc2x"]))
    False
    """
    version = re.fullmatch(
        r"v?(\d+)\.(\d+)\.(\d+)(?:-rc\.?(\d+))?(?:\+[\w.-]+)?(?:\s+\([^)]*\))?",
        output.strip(),
    )
    if not version:
        return False
    release = tuple(map(int, version.group(1, 2, 3)))
    if release != (1, 0, 0):
        return release > (1, 0, 0)
    return version[4] is None or int(version[4]) >= 3


if __name__ == "__main__":
    actual = subprocess.check_output(["moonc", "-v"], text=True, stderr=subprocess.STDOUT).strip()
    print("moonc", actual)
    if not supported(actual):
        raise SystemExit("Required: moonc >= 1.0.0-rc3. See https://www.moonbitlang.com/download")
