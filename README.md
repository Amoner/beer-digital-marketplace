# Beer Digital — Claude Code Plugins

A small plugin marketplace for Claude Code, by Beer Digital LLC.

## Add this marketplace

```bash
claude plugin marketplace add Amoner/beer-digital-marketplace
# or, from a local clone:
# claude plugin marketplace add ./beer-digital-marketplace
```

## Plugins

| Plugin | What it does |
| ------ | ------------ |
| [`daily-study-guide`](./plugins/daily-study-guide) | Logs your Claude Code sessions and generates an end-of-day study guide — what you did, why, the tech used, decisions, and lessons. |

```bash
claude plugin install daily-study-guide@beer-digital
```

Update later with `claude plugin update daily-study-guide` (run `claude plugin marketplace update beer-digital` first to refresh the marketplace).

## Adding more plugins later

Drop a new plugin under `plugins/<name>/` (each with its own `.claude-plugin/plugin.json`) and add an entry to `.claude-plugin/marketplace.json`. Run `claude plugin validate ./plugins/<name>` to check it before publishing.

## Development

Working on the plugin itself with Claude Code? Start here:

- **[CLAUDE.md](./CLAUDE.md)** — auto-loaded project memory: architecture, the invariants not to break, and the dev loop.
- **[DEVELOPMENT.md](./DEVELOPMENT.md)** — setup, testing tricks, design rationale, and roadmap.
- **`.claude/settings.json`** — pre-approves the common safe dev commands so the local loop is smooth.

```bash
cd beer-digital-marketplace
claude --plugin-dir ./plugins/daily-study-guide   # load locally
/reload-plugins                                    # after edits
```
