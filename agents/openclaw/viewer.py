#!/usr/bin/env python3
"""Loopback forwarder for `./hiveyard agent view`.

    viewer.py PORT -- COMMAND [ARG ...]

Listens on 127.0.0.1:PORT and, for every connection, runs COMMAND and pipes the
connection's bytes to its stdin and its stdout back. The dispatcher passes a
`container exec -i ... node -e ...` command that connects to the OpenClaw Gateway on
the container's own loopback, so nothing is published on any container network and
the Gateway keeps its loopback-only bind.

The listener is bound to 127.0.0.1 only (never a wildcard address), serves nothing on
its own, and runs in the foreground until interrupted. Standard library only
(Python 3.9). Exit status: 0 on interrupt, 2 for bad arguments, 1 if the port cannot
be bound.
"""
import asyncio
import signal
import sys

CHUNK = 65536
HOST = "127.0.0.1"
# After the client side ends, how long the other direction may keep draining its reply.
GRACE_SECONDS = 5


def parse(argv):
    """PORT -- COMMAND...  ->  (port, command), or None when malformed."""
    if len(argv) < 4 or argv[2] != "--":
        return None
    raw = argv[1]
    if not (raw.isascii() and raw.isdigit()) or not 1 <= int(raw) <= 65535:
        return None
    return int(raw), argv[3:]


async def pump(reader, writer):
    """Copy until EOF or an error, then close the writing side."""
    try:
        while True:
            data = await reader.read(CHUNK)
            if not data:
                break
            writer.write(data)
            await writer.drain()
    except (ConnectionError, OSError, asyncio.CancelledError):
        pass
    finally:
        try:
            writer.close()
        except (ConnectionError, OSError, RuntimeError):
            pass


def make_handler(command):
    async def handle(reader, writer):
        try:
            proc = await asyncio.create_subprocess_exec(
                *command,
                stdin=asyncio.subprocess.PIPE,
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.DEVNULL,
            )
        except OSError as exc:
            print("viewer: cannot run %s: %s" % (command[0], exc.strerror or exc), file=sys.stderr, flush=True)
            writer.close()
            return
        up = asyncio.ensure_future(pump(reader, proc.stdin))
        down = asyncio.ensure_future(pump(proc.stdout, writer))
        # The Gateway closing its socket (the exec ends) ends the browser's connection at once.
        # A browser that closes or half-closes its side only ends the exec's input: the reply
        # is let drain for a few seconds, then the exec is stopped.
        done, _ = await asyncio.wait([up, down], return_when=asyncio.FIRST_COMPLETED)
        if down not in done:
            try:
                await asyncio.wait_for(asyncio.shield(down), GRACE_SECONDS)
            except asyncio.TimeoutError:
                pass
        for task in (up, down):
            task.cancel()
        try:
            proc.kill()
        except ProcessLookupError:
            pass
        await proc.wait()
        writer.close()

    return handle


async def serve(port, command):
    try:
        server = await asyncio.start_server(make_handler(command), HOST, port)
    except OSError as exc:
        print("viewer: cannot listen on %s:%d: %s" % (HOST, port, exc.strerror or exc), file=sys.stderr, flush=True)
        return 1
    print("viewer: listening on %s:%d" % (HOST, port), flush=True)
    stop = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGINT, signal.SIGTERM):
        loop.add_signal_handler(sig, stop.set)
    await stop.wait()
    server.close()
    return 0


def main(argv):
    parsed = parse(argv)
    if parsed is None:
        print("usage: viewer.py PORT -- COMMAND [ARG ...]", file=sys.stderr)
        return 2
    return asyncio.run(serve(*parsed))


if __name__ == "__main__":
    sys.exit(main(sys.argv))
