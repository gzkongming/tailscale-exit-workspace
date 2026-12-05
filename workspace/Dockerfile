# build.sh resolves the current supported LTS before building.
ARG UBUNTU_IMAGE=ubuntu:latest
FROM ${UBUNTU_IMAGE}

ENV DEBIAN_FRONTEND=noninteractive \
    TZ=America/Toronto

# Tooling: a curated minimal set (installed without recommends to stay lean), plus two
# meta-packages installed WITH recommends so each task is complete:
#   - ubuntu-standard: the everyday commands the minimal image drops
#     (rsync, lsof, strace, tcpdump, mtr, man-db, file, bzip2, cron, ...)
#   - build-essential: gcc/g++/make/libc6-dev for building native dependencies
# Quebec settings: Canadian English and the Montreal time zone (America/Montreal is
# only a legacy alias of America/Toronto). Only en_CA.UTF-8 is generated.
# Documents: LibreOffice Writer converts generated .docx to PDF and poppler-utils renders
# PDF pages as images, so layouts can be checked; Noto CJK has bold weights for Chinese.
# ping and mtr ship with the file capability cap_net_raw, which the container drops, so
# exec fails ("Operation not permitted"). Without it they use unprivileged ICMP sockets
# (net.ipv4.ping_group_range), so the capability is removed.
RUN apt-get update && apt-get install -y --no-install-recommends \
        bash-completion bind9-dnsutils ca-certificates curl git htop iproute2 iputils-ping \
        jq less libcap2-bin locales ncal netcat-openbsd openssh-client procps ripgrep sudo tmux traceroute \
        tzdata vim \
        fonts-noto-cjk libreoffice-writer-nogui poppler-utils \
    && apt-get install -y build-essential ubuntu-standard \
    && getcap -r /usr 2>/dev/null | awk '/cap_net_raw/ {print $1}' | xargs -r -n 1 setcap -r \
    && sed -i 's/^# *\(en_CA.UTF-8 UTF-8\)/\1/' /etc/locale.gen && locale-gen \
    && printf 'LANG=en_CA.UTF-8\nLANGUAGE=en_CA:en\nLC_ALL=en_CA.UTF-8\n' > /etc/default/locale \
    && ln -sf "/usr/share/zoneinfo/${TZ}" /etc/localtime && echo "${TZ}" > /etc/timezone \
    && (userdel -r ubuntu 2>/dev/null || true) \
    && useradd -m -s /bin/bash -u 1000 dev \
    && echo 'dev ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/dev && chmod 440 /etc/sudoers.d/dev \
    && rm -rf /var/lib/apt/lists/*

# Interactive bash keeps 9999 commands and shows date, time and the numeric offset.
# The clock is America/Toronto, set above. This updates the skeleton and the image
# copy of /home/dev. A home volume already in use is not rewritten by a rebuild.
RUN set -eu; \
    for f in /etc/skel/.bashrc /home/dev/.bashrc; do \
        sed -i \
            -e 's/^HISTSIZE=1000$/HISTSIZE=9999/' \
            -e 's/^HISTFILESIZE=2000$/HISTFILESIZE=9999/' \
            "$f"; \
        grep -q '^HISTSIZE=9999$' "$f"; \
        grep -q '^HISTFILESIZE=9999$' "$f"; \
        if ! grep -q '^HISTTIMEFORMAT=' "$f"; then \
            printf "%s\n" "HISTTIMEFORMAT='%F %T %z '" >> "$f"; \
        fi; \
        grep -q "^HISTTIMEFORMAT='%F %T %z '$" "$f"; \
    done \
    && chown dev:dev /home/dev/.bashrc \
    && chmod 644 /home/dev/.bashrc

# Fixed here (not inherited from whoever runs `docker exec`), so a client's zh_CN
# settings can't leak in
ENV LANG=en_CA.UTF-8 \
    LANGUAGE=en_CA:en \
    LC_ALL=en_CA.UTF-8 \
    PATH=/home/dev/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# Claude Code sends nothing to Anthropic beyond what using the model needs: no usage
# metrics, error reports, /feedback, surveys, feature-flag fetches or auto-updates.
# NONESSENTIAL_TRAFFIC covers most of these; the others are set too so each one
# stays off on its own. Update by hand with `claude update`.
ENV CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 \
    DISABLE_TELEMETRY=1 \
    DO_NOT_TRACK=1 \
    DISABLE_ERROR_REPORTING=1 \
    DISABLE_FEEDBACK_COMMAND=1 \
    CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY=1 \
    CLAUDE_CODE_ENABLE_TELEMETRY=0 \
    CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL=1

# Vim must not grab the mouse, so the terminal and tmux can select and copy.
# Source defaults.vim before skip_defaults_vim, or the source is a no-op.
RUN printf '%s\n' \
        '" Terminal and tmux handle selection and copying.' \
        'source $VIMRUNTIME/defaults.vim' \
        'set mouse=' \
        'let g:skip_defaults_vim = 1' \
        > /etc/vim/vimrc.local \
    && grep -qx 'set mouse=' /etc/vim/vimrc.local

# Claude Code UI: no mouse capture, so the terminal/tmux handles selecting and copying
# text natively (CLAUDE_CODE_DISABLE_MOUSE_CLICKS=1 would keep wheel scrolling instead)
ENV CLAUDE_CODE_DISABLE_MOUSE=1

# Claude Code login: a `claude setup-token` token kept in the home volume (never in the
# image or the repo), exported for login shells
RUN echo '[ -r "$HOME/.claude/oauth-token" ] && export CLAUDE_CODE_OAUTH_TOKEN="$(cat "$HOME/.claude/oauth-token")"' \
        > /etc/profile.d/claude-oauth-token.sh

USER dev
WORKDIR /home/dev
CMD ["sleep", "infinity"]
