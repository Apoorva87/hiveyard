#!/bin/sh
# Invoked only for desktop-enabled agents, as the container's ordinary user.
set -eu
umask 077
mkdir -p "$XDG_RUNTIME_DIR"
tigervncpasswd -f < /config/desktop-password > "$XDG_RUNTIME_DIR/vnc-passwd"
exec tigervncserver :1 -localhost yes -rfbport 5900 -SecurityTypes VncAuth \
    -PasswordFile "$XDG_RUNTIME_DIR/vnc-passwd" -AlwaysShared -nolisten tcp \
    -geometry 1920x1080 -depth 24 -desktop 'Hiveyard OpenClaw' -xstartup /usr/bin/startxfce4
