# AgentQuota

macOS のメニューバーアプリです。

## 開発環境

ツールは [mise](https://mise.jdx.dev/) で管理しています。タスクは `mise tasks` で一覧できます。

```sh
mise install
mise exec -- hk install   # git hook を登録する
cp Config/Local.xcconfig.example Config/Local.xcconfig   # DEVELOPMENT_TEAM を設定する
```

CI はなく、検査は [hk](https://hk.jdx.dev/) の git hook で行います。

- pre-commit: ステージしたファイルに swift-format・SwiftLint などの軽い検査をかける
- pre-push: `mise run test` でアプリをビルドし、テストを実行する
