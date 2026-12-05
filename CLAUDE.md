# Claude Code Notes

開発原則・検証コマンド・Cua Driver ルールはすべて [`AGENTS.md`](AGENTS.md) を正本とする。
コード構造の探索は `codebase-memory-mcp` と [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) を起点にし、UI デバッグは `app/test/golden/` を優先して実アプリ操作のみ `cua-driver` を使う。
