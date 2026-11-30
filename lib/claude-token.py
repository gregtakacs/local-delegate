#!/usr/bin/env python3
"""The Claude worker's token file: validate it, scrub it from logs, tell its age.

The token (made once with `claude setup-token`) lives in the file DELEGATE_CLAUDE_TOKEN_FILE and
nowhere else. This script is the only code on the host that reads it, and it never prints it:
every message names the problem, never the contents.

  claude-token.py check FILE          exit 0 if FILE is a usable token file, else a message in words
  claude-token.py redact FILE PATH... replace the token (and any other Anthropic OAuth-token-shaped
                                      string) in each PATH with [redacted]; for the round's
                                      events.jsonl and stderr.log
  claude-token.py age FILE            "N day(s) old", for `delegate doctor`
"""
import os
import re
import stat
import sys
import time

MAX_FILE = 8192            # a token is well under 1 KB; a bigger file is not one
MIN_LEN, MAX_LEN = 8, 4096
VALID = re.compile(rb"[!-~]+")                       # printable ASCII, no whitespace, no controls
SHAPED = re.compile(rb"sk-ant-[A-Za-z0-9_-]{16,}")   # any token of the same family
MARK = b"[redacted]"
MAX_SCRUB = 256 * 1024 * 1024   # a log bigger than this is not scrubbed (never read whole into memory)


class Bad(Exception):
    pass


def read_token(path):
    """The token's bytes, or Bad with a message that never includes the file's contents."""
    if not path:
        raise Bad("DELEGATE_CLAUDE_TOKEN_FILE is not set (make a token with `claude setup-token`, "
                  "store it in a file with mode 600 outside every repo, and name the file there)")
    try:
        st = os.stat(path)
    except FileNotFoundError:
        raise Bad(f"DELEGATE_CLAUDE_TOKEN_FILE does not exist: {path}")
    except OSError as e:
        raise Bad(f"DELEGATE_CLAUDE_TOKEN_FILE is not readable: {path} ({e.strerror})")
    if not stat.S_ISREG(st.st_mode):
        raise Bad(f"DELEGATE_CLAUDE_TOKEN_FILE must be a regular file: {path}")
    if st.st_mode & 0o077:
        raise Bad(f"DELEGATE_CLAUDE_TOKEN_FILE {path} has mode {st.st_mode & 0o777:03o}: it holds a "
                  "credential, so it must not be readable by group or others (chmod 600)")
    if st.st_size > MAX_FILE:
        raise Bad(f"DELEGATE_CLAUDE_TOKEN_FILE is too long to be a token ({st.st_size} bytes): {path}")
    try:
        with open(path, "rb") as f:
            raw = f.read(MAX_FILE + 1)
    except OSError as e:
        raise Bad(f"DELEGATE_CLAUDE_TOKEN_FILE is not readable: {path} ({e.strerror})")
    if len(raw) > MAX_FILE:
        raise Bad(f"DELEGATE_CLAUDE_TOKEN_FILE is too long to be a token: {path}")
    tok = raw.strip()
    if not tok:
        raise Bad(f"DELEGATE_CLAUDE_TOKEN_FILE is empty: {path}")
    if b"\n" in tok or b"\r" in tok:
        raise Bad(f"DELEGATE_CLAUDE_TOKEN_FILE must hold one line, the token alone: {path}")
    if not (MIN_LEN <= len(tok) <= MAX_LEN) or not VALID.fullmatch(tok):
        raise Bad(f"DELEGATE_CLAUDE_TOKEN_FILE does not look like a token (one printable run of "
                  f"{MIN_LEN}-{MAX_LEN} characters, no spaces or control characters): {path}")
    return tok


def redact_file(path, token):
    """Scrub one file in place (bytes: a non-UTF-8 stream is still scrubbed). A missing file, a
    symlink or anything that is not a regular file is nothing to do. `token` may be None (the
    token file is gone): then only token-shaped strings go. Returns True if it changed."""
    try:
        st = os.lstat(path)
        if not stat.S_ISREG(st.st_mode) or st.st_size > MAX_SCRUB:
            return False
        with open(path, "rb") as f:
            data = f.read()
    except OSError:
        return False
    new = data.replace(token, MARK) if token else data
    new = SHAPED.sub(MARK, new)
    if new == data:
        return False
    tmp = f"{path}.redact.{os.getpid()}"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, st.st_mode & 0o777)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(new)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise
    return True


def redact_path(path, token):
    """A file, or a folder walked without following symlinks (the Claude CLI's own session store
    in the task's HOME keeps every tool result it saw, so a token a worker echoed lands there)."""
    if os.path.isdir(path) and not os.path.islink(path):
        for root, dirs, files in os.walk(path, followlinks=False):
            for n in files:
                redact_file(os.path.join(root, n), token)
    else:
        redact_file(path, token)


def main(argv):
    if len(argv) < 3 or argv[1] not in ("check", "redact", "age"):
        sys.stderr.write(__doc__)
        return 2
    cmd, tokfile = argv[1], argv[2]
    try:
        tok = read_token(tokfile)
    except Bad as e:
        sys.stderr.write(f"delegate: {e}\n")
        if cmd == "redact":      # still scrub what has the token's shape, then report the failure
            for p in argv[3:]:
                redact_path(p, None)
        return 1
    if cmd == "check":
        return 0
    if cmd == "age":
        days = int((time.time() - os.stat(tokfile).st_mtime) // 86400)
        print(f"{days} day{'' if days == 1 else 's'} old")
        return 0
    for p in argv[3:]:
        redact_path(p, tok)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
