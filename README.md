# AgentQuota

コーディングエージェント（agy・Claude Code・Codex）のサブスクリプション枠の残量を表示する、macOS のメニューバーアプリです。

## インストール

macOS 27 以降で動きます。

```sh
brew install --cask gin0606/tap/agent-quota
```

Claude Code の残量は、設定画面で連携を有効にすると表示されます。連携は `~/.claude/settings.json` の `statusLine` を書き換えるので、アンインストールする前に設定画面で解除してください。解除すると元の `statusLine` に戻ります。

## 開発環境

ツールは [mise](https://mise.jdx.dev/) で管理しています。タスクは `mise tasks` で一覧できます。

```sh
mise install
mise exec -- hk install   # git hook を登録する
cp Config/Local.xcconfig.example Config/Local.xcconfig   # DEVELOPMENT_TEAM を設定する
```

ビルドには Xcode 27.2 以降が必要です。

テストや lint を行う CI はなく、検査は [hk](https://hk.jdx.dev/) の git hook で行います。

- pre-commit: ステージしたファイルに swift-format・SwiftLint などの軽い検査をかける
- pre-push: `mise run test` でアプリをビルドし、テストを実行する

Debug ビルド（AgentQuota Dev）は、設定・ログイン項目・Claude Code 連携をインストール済みのアプリと共有しません。連携を有効にしても `~/.claude/settings.json` は変わらないので、連携を試すときは Debug ビルド用の設定を渡して起動します。

```sh
claude --settings ~/Library/Application\ Support/AgentQuota\ Dev/claude/settings.json
```

## リリース

`vX.Y.Z` 形式のタグを push すると、[Release workflow](.github/workflows/release.yml) がビルド・署名・公証・GitHub Release の作成・[homebrew-tap](https://github.com/gin0606/homebrew-tap) の cask の更新を行います。アプリの版はタグから決まります。
