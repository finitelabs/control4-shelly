"""Check that the built shelly.c4z holds, under c4z/, the .c4z of each other driver the build ships, at its own version,
which the driver takes its copies to be at. make verify runs it.

    check_carried.py <build> [<build> ...]
"""

import sys
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))
from package import c4z_version  # noqa: E402

HOST = "shelly.c4z"
FOLDER = "c4z/"


def problems(packages: Path) -> list[str]:
    host = packages / HOST
    shipped = {p.name: p for p in packages.glob("*.c4z") if p.name != HOST}
    if not host.is_file() or not shipped:
        return [f"{packages} has no {HOST} and companions to check"]
    with zipfile.ZipFile(host) as zf:
        carried = {
            name[len(FOLDER) :]: zf.read(name)
            for name in zf.namelist()
            if name.startswith(FOLDER) and not name.endswith("/")
        }
    found = [
        f"{host} carries {name}, which the build doesn't ship"
        for name in sorted(carried.keys() - shipped.keys())
    ]
    version = c4z_version(host)
    for name, package in sorted(shipped.items()):
        if name not in carried:
            found.append(f"{host} doesn't carry {name}")
        elif carried[name] != package.read_bytes():
            found.append(f"{host} carries another {name} than {package}")
        elif c4z_version(package) != version:
            found.append(f"{host} is version {version}, not the version of its {name}")
    if not found:
        print(f"{host}: carries {', '.join(sorted(carried))}, each at {version}")
    return found


def main(builds: list[str]) -> int:
    found = [p for build in builds for p in problems(Path("dist") / build / "c4z")]
    for problem in found:
        print(f"Error: {problem}", file=sys.stderr)
    return 1 if found or not builds else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
