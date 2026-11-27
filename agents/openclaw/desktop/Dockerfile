# The optional desktop layer for a contained OpenClaw agent (./hiveyard agent desktop NAME enable).
#
# OpenClaw's Control UI can show a desktop of the agent's own Linux system. Its managed Desktop
# panel needs a VNC server and a desktop session that the official image does not contain
# (Xtigervnc, tigervncpasswd, startxfce4 and dbus-daemon are absent). This adds exactly those,
# from Debian's package archive, on top of the base image pinned by digest in versions.lock.
# Nothing else changes: same user, same entrypoint, no new ports.
#
# The Debian packages are NOT pinned: the layer is as current as the archive on the day it is built.
ARG BASE
FROM ${BASE}
USER root
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      tigervnc-standalone-server tigervnc-tools dbus-daemon \
      xfce4-session xfce4-panel xfdesktop4 xfwm4 xfce4-terminal fonts-dejavu-core \
 && rm -rf /var/lib/apt/lists/*
USER node
