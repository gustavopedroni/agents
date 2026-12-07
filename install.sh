#!/usr/bin/env bash
# Instala skills, plugins (MCPs) e settings deste repo para o usuário atual. Idempotente.
# uso: curl -fsSL https://raw.githubusercontent.com/gustavopedroni/agents/main/install.sh | bash
#   ou: ./install.sh (a partir do clone)
set -euo pipefail

main() { # wrapper: com curl|bash, o bash lê o script inteiro antes de executar
  REPO_URL="${AGENTS_REPO_URL:-https://github.com/gustavopedroni/agents.git}"
  for c in git npx jq; do command -v "$c" >/dev/null || { echo "falta: $c" >&2; exit 1; }; done

  DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
  if [ ! -f "$DIR/claude/settings.json" ]; then # via curl: clona/atualiza
    DIR="${AGENTS_DIR:-$HOME/.local/share/agents}"
    if [ -d "$DIR/.git" ]; then git -C "$DIR" pull --ff-only; else git clone "$REPO_URL" "$DIR"; fi
  fi

  # Lock do npx skills vira symlink para o repo: add/remove/update -g já gravam aqui
  mkdir -p ~/.agents
  [ -e ~/.agents/.skill-lock.json ] && [ ! -L ~/.agents/.skill-lock.json ] && mv ~/.agents/.skill-lock.json ~/.agents/.skill-lock.json.bak
  ln -sfn "$DIR/skills-lock.json" ~/.agents/.skill-lock.json

  # Skills → ~/.agents/skills (canônico) + symlink em ~/.claude/skills e ~/.qwen/skills
  # 2+ agentes = modo symlink (com 1 só, o npx skills copia e ignora ~/.agents); universal = ~/.agents/skills
  # Reinstala tudo sempre: após um `git pull` o lock já tem os hashes novos e o `npx skills update` acharia que está em dia
  skill() { npx -y skills add "$@" -g -a universal -a claude-code -a qwen-code -y </dev/null; } # </dev/null: não consumir o stdin do while
  jq -r '.skills | to_entries | map(select(.value.sourceType != "local")) | group_by(.value.source)[]
    | "\(.[0].value.source) \(map(.key) | join(" "))"' "$DIR/skills-lock.json" |
    while read -r src names; do skill "$src" --skill $names; done # 1 clone por origem; $names sem aspas de propósito
  skill "$DIR" --skill '*' # skills próprias

  # Qwen Code: os mesmos plugins do Claude como extensões (o qwen converte plugin de marketplace do Claude: owner/repo:plugin)
  S="$DIR/claude/settings.json"
  if command -v qwen >/dev/null; then
    # figma fica de fora: o MCP remoto do Figma só aceita clientes aprovados e recusa o qwen (403 no registro OAuth)
    # mattpocock-skills vem de um clone local, logo abaixo
    jq -r '.extraKnownMarketplaces as $m | .enabledPlugins | to_entries[] | select(.value) | .key
      | select(startswith("figma@") or startswith("mattpocock-skills@") | not) | split("@")
      | "\($m[.[1]].source.repo):\(.[0])"' "$S" | while read -r p; do qwen extensions install "$p" --consent </dev/null || true; done
    # shortcut: o release do mattpocock-skills tem symlink (AGENTS.md), que o qwen 0.29 recusa, e o clone de fallback cai na
    # pasta suja. Clone local (o repo é um marketplace dele mesmo) até o qwen corrigir; o update --all segue o clone.
    M="$HOME/.local/share/qwen-plugin-src/mattpocock-skills"
    git -C "$M" pull -q --ff-only 2>/dev/null || git clone -q --depth 1 https://github.com/mattpocock/skills.git "$M" || true
    qwen extensions install "$M:mattpocock-skills" --consent </dev/null || true
    qwen extensions update --all </dev/null || true # install não atualiza o que já existe
    # shortcut: o qwen 0.29 aninha ou perde o mcp.json ({"mcpServers": {...}}) dos plugins do Claude; refaz no formato do qwen
    # (http → httpUrl). Remover quando `qwen mcp list` mostrar atlassian/figma certos sem isto.
    for d in ~/.qwen/extensions/*/; do
      f=$(jq -r '.mcpServers | strings' "$d/.claude-plugin/plugin.json" 2>/dev/null || true) # arquivo que o Claude usa
      for f in "$d/${f:-.mcp.json}" "$d/mcp.json"; do [ -f "$f" ] && break; done
      [ -f "$f" ] || continue
      jq --slurpfile m "$f" '.mcpServers = ($m[0].mcpServers // $m[0] | map_values(
          if .type == "sse" then {url, headers} elif .url then {httpUrl: .url, headers} else del(.type) end
          | with_entries(select(.value != null))))' "$d/qwen-extension.json" >"$d/.q.tmp" && mv "$d/.q.tmp" "$d/qwen-extension.json"
    done
    # No lugar dele, Figma só leitura via Framelink (REST API). Token pessoal em ~/.qwen/.env: FIGMA_API_KEY=...
    qwen mcp add -s user -e 'FIGMA_API_KEY=$FIGMA_API_KEY' figma npx -y figma-developer-mcp --stdio </dev/null || true
  fi

  # Claude Code: marketplaces + plugins (trazem os MCPs) + settings
  command -v claude >/dev/null || return 0
  jq -r '.extraKnownMarketplaces[].source | .repo // .url' "$S" | while read -r m; do claude plugin marketplace add "$m" </dev/null || true; done
  jq -r '.enabledPlugins | to_entries[] | select(.value) | .key' "$S" | while read -r p; do claude plugin install "$p" </dev/null || true; done
  jq -r '.enabledPlugins | to_entries[] | select(.value | not) | .key' "$S" | while read -r p; do claude plugin disable "$p" </dev/null || true; done
  [ -e ~/.claude/settings.json ] && [ ! -L ~/.claude/settings.json ] && mv ~/.claude/settings.json ~/.claude/settings.json.bak
  ln -sfn "$S" ~/.claude/settings.json # por último: `claude plugin` escreve no settings
}

main "$@"
