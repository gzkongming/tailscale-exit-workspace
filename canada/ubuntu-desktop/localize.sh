#!/bin/bash
# Quebec settings inside the rootfs (run as fake root via enter.sh): Canadian English
# (en_CA.UTF-8) and the Montreal time zone, plus the en-CA Firefox language pack and
# spell-check dictionary. The desktop itself gets LANG/TZ from enter.sh (no PAM), and
# Firefox's en-CA policy is rootfs/etc/firefox/policies/policies.json.
set -euxo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y locales tzdata firefox-locale-en hunspell-en-ca
sed -i 's/^# *en_CA.UTF-8 UTF-8/en_CA.UTF-8 UTF-8/' /etc/locale.gen
locale-gen
update-locale LANG=en_CA.UTF-8 LANGUAGE=en_CA:en
ln -sf /usr/share/zoneinfo/America/Toronto /etc/localtime
echo America/Toronto > /etc/timezone
apt-get clean
echo LOCALIZE_DONE
