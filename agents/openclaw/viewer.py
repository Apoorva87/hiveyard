#!/usr/bin/env python3
"""Loopback forwarder for `./hiveyard agent view`.

    viewer.py PORT [--server-first] -- COMMAND [ARG ...]

Listens on 127.0.0.1:PORT and, for every connection that sends something, runs COMMAND and
pipes the connection's bytes to its stdin and its stdout back. The dispatcher passes a
`container exec -i ... node -e ...` command that connects to the OpenClaw Gateway on the
container's own loopback, so nothing is published on any container network and the Gateway
keeps its loopback-only bind.

The listener is bound to 127.0.0.1 only (never a wildcard address), serves nothing on its
own, and runs in the foreground until interrupted (SIGINT, SIGTERM or SIGHUP). It needs no
credential to be reached, so it protects the Mac and the container by limits instead:

  - a command is started only once the client has sent its first bytes, so a connection
    that stays silent costs a socket, not a process, and is closed after FIRST_BYTE_SECONDS;
  - --server-first starts the command immediately for VNC, caps it at four clients, and
    waits FIRST_BYTE_SECONDS for a client response;
  - at most MAX_CONNECTIONS connections are served at once; more are closed at once;
  - a connection with no traffic in either direction for IDLE_SECONDS is closed;
  - on shutdown every started command is killed and reaped before the viewer exits.

Standard library only (Python 3.9). Exit status: 0 on interrupt, 2 for bad arguments, 1 if
the port cannot be bound.
"""
import asyncio
import signal
import sys

CHUNK = 65536
HOST = "127.0.0.1"
MAX_CONNECTIONS = 32       # the Control UI uses a handful; this is a ceiling, not a target
FIRST_BYTE_SECONDS = 15    # a client must speak first (HTTP and WebSocket clients do)
IDLE_SECONDS = 900         # no bytes either way for this long closes the connection
# After the client side ends, how long the other direction may keep draining its reply.
GRACE_SECONDS = 5


def parse(argv):
    """PORT -- COMMAND...  ->  (port, command), or None when malformed."""
    server_first = argv[2:3] == ["--server-first"]
    separator = 3 if server_first else 2
    if len(argv) < separator + 2 or argv[separator] != "--":
        return None
    raw = argv[1]
    if not (raw.isascii() and raw.isdigit()) or not 1 <= int(raw) <= 65535:
        return None
    return int(raw), argv[separator+1:], server_first


async def pump(reader, writer, idle, first_timeout=None):
    """Copy until EOF, an error or IDLE seconds of silence, then close the writing side.
    Returns the number of bytes copied."""
    total = 0
    try:
        while True:
            data = await asyncio.wait_for(reader.read(CHUNK), first_timeout if total == 0 and first_timeout else idle)
            if not data:
                break
            writer.write(data)
            await writer.drain()
            total += len(data)
    except (ConnectionError, OSError, asyncio.TimeoutError):
        pass
    finally:
        try:
            writer.close()
        except (ConnectionError, OSError, RuntimeError):
            pass
    return total


class Viewer:
    def __init__(self, command, server_first=False):
        self.server_first = server_first
        self.command = command
        self.active = set()      # handler tasks currently serving a connection
        self.warned = False      # one diagnostic about a failing command is enough

    def note(self, message):
        print("viewer: " + message, file=sys.stderr, flush=True)

    async def handle(self, reader, writer):
        task = asyncio.current_task()
        if len(self.active) >= (4 if self.server_first else MAX_CONNECTIONS):
            writer.close()
            return
        self.active.add(task)
        proc = None
        try:
            first = b""
            if not self.server_first:
                try:
                    first = await asyncio.wait_for(reader.read(CHUNK), FIRST_BYTE_SECONDS)
                except (ConnectionError, OSError, asyncio.TimeoutError):
                    first = b""
                if not first:
                    return
            try:
                proc = await asyncio.create_subprocess_exec(
                    *self.command,
                    stdin=asyncio.subprocess.PIPE,
                    stdout=asyncio.subprocess.PIPE,
                    stderr=asyncio.subprocess.DEVNULL,
                )
            except OSError as exc:
                self.note("cannot run %s: %s" % (self.command[0], exc.strerror or exc))
                return
            try:
                proc.stdin.write(first)
                await proc.stdin.drain()
            except (ConnectionError, OSError):
                pass
            up = asyncio.ensure_future(pump(reader, proc.stdin, IDLE_SECONDS, FIRST_BYTE_SECONDS if self.server_first else None))
            down = asyncio.ensure_future(pump(proc.stdout, writer, IDLE_SECONDS))
            # The Gateway closing its socket (the exec ends) ends the browser's connection at
            # once. A browser that closes or half-closes its side only ends the exec's input:
            # the reply is let drain for a few seconds, then the exec is stopped.
            done, _ = await asyncio.wait([up, down], return_when=asyncio.FIRST_COMPLETED)
            if down not in done:
                try:
                    await asyncio.wait_for(asyncio.shield(down), GRACE_SECONDS)
                except (asyncio.TimeoutError, asyncio.CancelledError):
                    pass
            relayed = down.result() if down.done() and not down.cancelled() else 0
            if down.done() and relayed == 0 and not self.warned:
                # The command's output ended without a single byte: if it exited by itself with an
                # error (rather than being stopped by us), say so once.
                try:
                    await asyncio.wait_for(asyncio.shield(proc.wait()), 1.0)
                except (asyncio.TimeoutError, asyncio.CancelledError):
                    pass
                if proc.returncode not in (None, 0):
                    self.warned = True
                    self.note("the command exited with status %s before replying (is the agent still running?)" % proc.returncode)
            for t in (up, down):
                t.cancel()
        finally:
            # Runs on every path, including a shutdown cancel: no command outlives its connection.
            if proc is not None:
                try:
                    proc.kill()
                except ProcessLookupError:
                    pass
                try:
                    await asyncio.shield(proc.wait())
                except (asyncio.CancelledError, Exception):
                    pass
            try:
                writer.close()
            except (ConnectionError, OSError, RuntimeError):
                pass
            self.active.discard(task)


async def serve(port, command, server_first):
    viewer = Viewer(command, server_first)
    stop = asyncio.Event()
    loop = asyncio.get_running_loop()
    # Handlers first, so a signal that arrives right after "listening" is a clean stop.
    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        loop.add_signal_handler(sig, stop.set)
    try:
        server = await asyncio.start_server(viewer.handle, HOST, port)
    except OSError as exc:
        print("viewer: cannot listen on %s:%d: %s" % (HOST, port, exc.strerror or exc), file=sys.stderr, flush=True)
        return 1
    print("viewer: listening on %s:%d" % (HOST, port), flush=True)
    await stop.wait()
    server.close()
    tasks = list(viewer.active)
    for t in tasks:
        t.cancel()
    if tasks:
        await asyncio.gather(*tasks, return_exceptions=True)
    return 0


def main(argv):
    parsed = parse(argv)
    if parsed is None:
        print("usage: viewer.py PORT [--server-first] -- COMMAND [ARG ...]", file=sys.stderr)
        return 2
    return asyncio.run(serve(*parsed))


if __name__ == "__main__":
    sys.exit(main(sys.argv))
