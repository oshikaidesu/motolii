# Claude Code Notes

開発原則・検証コマンド・Cua Driver ルールはすべて [`AGENTS.md`](AGENTS.md) を正本とする。
コード構造の探索は `codebase-memory-mcp` と [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) を起点にし、UI 検証はウィジェット／不変条件テストを優先して、実アプリ確認・操作には `marionette_flutter` / `cua-driver` を使う。
