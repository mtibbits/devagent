"""A stand-in for wsl.exe (#974), run by the sweeper through its test seam.

WSL_STUB_DIR holds the scenario:
  list.bin    what --list prints, byte for byte (missing: nothing)
  list.rc     its exit code (missing: 0)
  list.hang   --list hangs
  <name>.mode one word for that distro (<name> in lower case):
              real      run the given command here (Linux: the real `tokens` verb)
              killed gone survived    a canned answer that says so of every token,
                        but the token in <name>.survivor survives
              cut       a canned answer with no `end` line
              rootcut   the same for -u root, `gone` for the default user
              fail      exit 1, no output
              noroot    `fail` for -u root, else `real` on Linux and `killed` elsewhere
              hang      never answers
calls.log gets a line per call: the arguments, WSLENV, and whether the call's
environment holds DEVAGENT_RUN_TOKEN.
"""
import os
import subprocess
import sys
import time

here = os.environ["WSL_STUB_DIR"]
args = sys.argv[1:]


def put(data: bytes) -> None:
    sys.stdout.buffer.write(data)
    sys.stdout.buffer.flush()


def read(name: str, default: bytes) -> bytes:
    try:
        with open(os.path.join(here, name), "rb") as f:
            return f.read()
    except FileNotFoundError:
        return default


def hang() -> None:
    time.sleep(110)
    sys.exit(1)


with open(os.path.join(here, "calls.log"), "ab") as log:
    log.write(("%s\tWSLENV=%s\ttoken=%s\n" % (
        " ".join(args), os.environ.get("WSLENV", "-"),
        "set" if "DEVAGENT_RUN_TOKEN" in os.environ else "unset")).encode())

if "--list" in args:
    if os.path.exists(os.path.join(here, "list.hang")):
        hang()
    put(read("list.bin", b""))
    sys.exit(int(read("list.rc", b"0")))

distro = args[args.index("-d") + 1].lower()
root = "-u" in args and args[args.index("-u") + 1] == "root"
mode = read(distro + ".mode", b"fail").decode().strip()
command = args[args.index("-e") + 1:]
if mode == "noroot":
    mode = "fail" if root else "real" if sys.platform.startswith("linux") else "killed"
if mode == "rootcut":
    mode = "cut" if root else "gone"
if mode == "hang":
    hang()
if mode == "fail":
    sys.exit(1)
if mode == "real":
    out = subprocess.run(command, stdout=subprocess.PIPE).stdout
    if root:                       # the test user stands for root
        first, _, rest = out.partition(b"\n")
        out = b"scan\t1\t0\n" + rest if first.startswith(b"scan\t") else out
    put(out)
    sys.exit(0)
tokens = command[command.index("--") + 1:]
survivor = read(distro + ".survivor", b"").decode().strip()
states = {t: "survived" if t == survivor else "killed" if mode == "cut" else mode for t in tokens}
lines = ["scan\t1\t%d" % (0 if root else 1000)]
lines += ["proc\t%s\t4242\t99\t0\t%s\tsleep" % (t, "ended" if s == "killed" else s)
          for t, s in states.items() if s != "gone"]
lines += ["done\t%s\t%s" % (t, s) for t, s in states.items()]
if mode != "cut":
    lines.append("end\t7")
put(("\n".join(lines) + "\n").encode())
