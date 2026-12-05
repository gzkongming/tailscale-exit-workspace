#!/bin/bash
# XFCE4 desktop + TigerVNC + Firefox and baseline CLI utilities.
set -euxo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y \
    xfce4 xfce4-session xfce4-goodies xfce4-terminal \
    tigervnc-standalone-server tigervnc-tools \
    dbus-x11 x11-xserver-utils sudo procps ca-certificates curl \
    software-properties-common
add-apt-repository -y ppa:mozillateam/ppa
printf 'Package: firefox*\nPin: release o=LP-PPA-mozillateam\nPin-Priority: 1001\n' > /etc/apt/preferences.d/mozilla-firefox
apt-get update
apt-get install -y --allow-downgrades firefox
apt-get install -y fonts-noto-cjk git wget htop iftop iputils-ping tmux vim python3 python3-pip
apt-get clean
echo INSTALL_DONE
