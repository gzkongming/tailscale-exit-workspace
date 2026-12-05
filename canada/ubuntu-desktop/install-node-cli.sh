#!/bin/bash
# Node.js LTS + current AI CLIs. bootstrap.sh supplies resolved Node and nvm inputs;
# standalone use follows the upstream stable nvm release and Node's current LTS.
set -euxo pipefail
export NVM_DIR=${NVM_DIR:-/usr/local/nvm} NODE_VERSION=${NODE_VERSION:-lts/*}
mkdir -p "$NVM_DIR"
if [ -s "$NVM_DIR/nvm.sh" ]; then
    : # Adopt an existing nvm; bootstrap prepares the Node archive outside PRoot.
elif [ -n "${NVM_INSTALLER:-}" ]; then
    PROFILE=/dev/null bash "$NVM_INSTALLER"
else
    NVM_VERSION=${NVM_VERSION:-$(curl -fsSL https://api.github.com/repos/nvm-sh/nvm/releases/latest | python3 -c 'import json,sys; print(json.load(sys.stdin)["tag_name"])')}
    curl -fsSL "https://raw.githubusercontent.com/nvm-sh/nvm/v${NVM_VERSION#v}/install.sh" -o /tmp/nvm-install.sh
    PROFILE=/dev/null bash /tmp/nvm-install.sh
fi
. "$NVM_DIR/nvm.sh"
nvm --version
nvm install -b "$NODE_VERSION"
nvm alias default "$NODE_VERSION"
npm install -g npm@latest
NODE_FULL="$(nvm version "$NODE_VERSION")"
for b in node npm npx; do ln -sf "$NVM_DIR/versions/node/$NODE_FULL/bin/$b" /usr/local/bin/$b; done
printf 'export NVM_DIR=%s\n[ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh"\n' "$NVM_DIR" > /etc/profile.d/nvm.sh
tools=(codex=@openai/codex opencode=opencode-ai claude=@anthropic-ai/claude-code
       copilot=@github/copilot gemini=@google/gemini-cli qodercli=@qoder-ai/qodercli)
packages=()
for tool in "${tools[@]}"; do packages+=("${tool#*=}"); done
npm install -g --include=optional \
    --allow-scripts=@anthropic-ai/claude-code,opencode-ai,@qoder-ai/qodercli,sharp,@github/keytar,node-pty \
    "${packages[@]}"
for tool in "${tools[@]}"; do
    cli=${tool%%=*}; package=${tool#*=}
    if ! "$(npm prefix -g)/bin/$cli" --version; then
        # A bulk npm install can omit a platform's native optional dependency.
        # Repair this package once using its normal upstream install path, then stop
        # if the actual command still fails; npm's success alone is not acceptance.
        npm install -g --include=optional "$package@latest"
        "$(npm prefix -g)/bin/$cli" --version || { echo "$cli is broken" >&2; exit 1; }
    fi
done
npm cache clean --force
echo NODE_CLI_DONE
