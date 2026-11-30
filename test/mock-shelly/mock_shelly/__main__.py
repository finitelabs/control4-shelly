"""Run mock Shelly devices.

Examples:
  python -m mock_shelly --instance 18101=2pm-gen4
  python -m mock_shelly --config instances/all.json
  python -m mock_shelly --list

A profile is a name from profiles/ or a path to a profile file. A config file is
{"host": "0.0.0.0", "instances": [{"port": 18101, "profile": "<name or path>",
"tls_port": 18443, "overrides": {...}}, ...]}; tls_port is optional and serves wss:// and
https:// with a throwaway CA (GET /_mock/ca.pem), and overrides replaces the profile's own
top-level keys, so one profile can run twice: in another of its device profiles
({"profile": "cover"}) under another MAC.

Each instance answers Shelly's API on its port and the control API under /_mock/ (GET /_mock
lists the actions).
"""

import argparse
import asyncio
import json
import logging
import signal
import sys
from pathlib import Path

from .device import ROOT
from .server import Instance

PROFILES = ROOT / "profiles"


def load_profile(ref):
    path = Path(ref)
    if not path.suffix:
        path = PROFILES / f"{ref}.json"
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def describe(prof):
    if prof["gen"] == 1:
        modes = "/".join(prof.get("modes", {})) or "-"
        return f"Gen1  {prof['type']:16} {modes:24} {prof['name']}"
    modes = "/".join(prof.get("profiles", {})) or "-"
    return f"Gen{prof['gen']}  {prof['model']:16} {modes:24} {prof['name']}"


def parse_args(argv):
    ap = argparse.ArgumentParser(
        prog="python -m mock_shelly",
        description=__doc__.split("\n\n")[0],
        epilog="\n\n".join(__doc__.split("\n\n")[1:]),
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    ap.add_argument("--config", help="JSON file listing instances")
    ap.add_argument(
        "--instance",
        action="append",
        default=[],
        metavar="PORT=PROFILE",
        help="one instance; repeatable",
    )
    ap.add_argument("--host", default=None, help="address to listen on (default 0.0.0.0)")
    ap.add_argument("--ip", help="address the instances report as their own")
    ap.add_argument("--list", action="store_true", help="list the bundled profiles")
    ap.add_argument("-v", "--verbose", action="store_true")
    return ap.parse_args(argv)


async def run(args):
    specs, host = [], args.host
    if args.config:
        with open(args.config, encoding="utf-8") as f:
            cfg = json.load(f)
        host = host or cfg.get("host")
        specs += [
            (int(i["port"]), i["profile"], i.get("tls_port"), i.get("overrides"))
            for i in cfg["instances"]
        ]
    for item in args.instance:
        port, _, ref = item.partition("=")
        specs.append((int(port), ref, None, None))
    if not specs:
        print("no instances: pass --instance or --config (see --help)", file=sys.stderr)
        return 2
    instances = []
    for port, ref, tls_port, overrides in specs:
        profile = load_profile(ref)
        profile.update(overrides or {})
        if args.ip:
            profile["ip"] = args.ip
        inst = Instance(profile, host or "0.0.0.0", port, tls_port=tls_port)
        await inst.start()
        tls = f", tls {inst.tls_port}" if inst.tls_port else ""
        print(f"{port}{tls}: {Path(ref).stem} ({describe(profile)})", flush=True)
        instances.append(inst)
    stop = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGINT, signal.SIGTERM):
        loop.add_signal_handler(sig, stop.set)
    await stop.wait()
    for inst in instances:
        await inst.stop()
    return 0


def main(argv=None):
    args = parse_args(sys.argv[1:] if argv is None else argv)
    logging.basicConfig(level=logging.DEBUG if args.verbose else logging.WARNING)
    if args.list:
        for p in sorted(PROFILES.glob("*.json")):
            print(f"{p.stem:20} {describe(load_profile(p))}")
        return 0
    return asyncio.run(run(args))


if __name__ == "__main__":
    sys.exit(main())
